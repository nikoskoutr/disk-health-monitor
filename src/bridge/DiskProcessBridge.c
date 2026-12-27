// ============================================================================
// File: DiskProcessBridge.c
// Module: Layer 1 (C11 / Darwin libproc Bridge)
// Purpose: Process I/O telemetry, per-mount open file blocker inspection,
//          TOCTOU-hardened signal verification, and background I/O throttling.
// Concurrency: Thread-safe; zero shared mutable global state.
// ============================================================================

#define _GNU_SOURCE
#include "DiskHealthBridge.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <errno.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/resource.h>

// ============================================================================
// MARK: - Internal PID Enumeration & Process Info Helpers
// ============================================================================

/**
 * @brief Enumerates all system PIDs via Darwin proc_listallpids.
 *
 * Note: Unlike proc_listpids (which returns byte counts), proc_listallpids returns
 * the number of PID entries directly. Caller must free *outHeapPids if non-NULL.
 */
static int listAllSystemPids(pid_t *stackBuf, size_t stackCap, pid_t **outPids, pid_t **outHeapPids) {
    *outPids = NULL;
    *outHeapPids = NULL;

    int estimatedCount = proc_listallpids(NULL, 0);
    if (estimatedCount <= 0) return 0;

    size_t capacity = (size_t)estimatedCount + 128;
    pid_t *buf = stackBuf;
    if (capacity > stackCap) {
        buf = (pid_t *)calloc(capacity, sizeof(pid_t));
        if (!buf) return 0;
        *outHeapPids = buf;
    }

    int actualCount = proc_listallpids(buf, (int)(capacity * sizeof(pid_t)));
    if (actualCount <= 0) {
        if (*outHeapPids) {
            free(*outHeapPids);
            *outHeapPids = NULL;
        }
        return 0;
    }
    if ((size_t)actualCount > capacity) {
        actualCount = (int)capacity;
    }

    *outPids = buf;
    return actualCount;
}

// ============================================================================
// MARK: - Process Disk I/O Telemetry via Darwin libproc (proc_pid_rusage)
// ============================================================================

int DiskSampleProcessIoMetrics(DiskProcessIoMetric *outArray, int maxCount) {
    if (!outArray || maxCount <= 0) return 0;

    pid_t stackPids[1024];
    pid_t *pids = NULL;
    pid_t *heapPids = NULL;
    int pidCount = listAllSystemPids(stackPids, 1024, &pids, &heapPids);
    if (pidCount <= 0 || !pids) return 0;

    int populated = 0;

    for (int i = 0; i < pidCount && populated < maxCount; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;

        struct rusage_info_v4 ru;
        memset(&ru, 0, sizeof(ru));
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) != 0) {
            continue;
        }

        // Include processes with non-zero disk I/O or the current process itself
        if (ru.ri_diskio_bytesread == 0 && ru.ri_diskio_byteswritten == 0 && pid != getpid()) {
            continue;
        }

        DiskProcessIoMetric *entry = &outArray[populated];
        memset(entry, 0, sizeof(DiskProcessIoMetric));
        entry->pid = (int32_t)pid;
        entry->diskBytesRead = ru.ri_diskio_bytesread;
        entry->diskBytesWritten = ru.ri_diskio_byteswritten;

        char nameBuf[128] = {0};
        if (proc_name(pid, nameBuf, sizeof(nameBuf) - 1) > 0 && nameBuf[0] != '\0') {
            strlcpy(entry->processName, nameBuf, sizeof(entry->processName));
        } else {
            snprintf(entry->processName, sizeof(entry->processName), "pid-%d", (int)pid);
        }
        populated++;
    }

    if (heapPids) free(heapPids);
    return populated;
}

// ============================================================================
// MARK: - Open File Blocker Inspector (DA-01)
// ============================================================================

static size_t normalizeMountPrefix(const char *mountPath, char *normOut, size_t normCap) {
    if (!mountPath || !normOut || normCap == 0) return 0;
    size_t len = strlcpy(normOut, mountPath, normCap);
    if (len >= normCap) return 0;
    while (len > 1 && normOut[len - 1] == '/') {
        normOut[--len] = '\0';
    }
    return len;
}

static bool pathMatchesMount(const char *filePath, const char *normMount, size_t mountLen) {
    if (!filePath || filePath[0] == '\0' || !normMount || mountLen == 0) return false;
    if (strcmp(normMount, "/") == 0) {
        // External volumes under /Volumes/* must never be misattributed to boot mount "/"
        if (strncmp(filePath, "/Volumes/", 9) == 0) {
            return false;
        }
        return filePath[0] == '/';
    }
    if (strncmp(filePath, normMount, mountLen) == 0 &&
        (filePath[mountLen] == '/' || filePath[mountLen] == '\0')) {
        return true;
    }
    // Handle APFS firmlinked system/user paths (including exact directory CWD) when inspecting /System/Volumes/Data
    if (strcmp(normMount, "/System/Volumes/Data") == 0) {
        static const char *const kDataPrefixes[] = {
            "/Users", "/Applications", "/Library", "/opt", "/usr/local", "/private/var"
        };
        for (size_t i = 0; i < sizeof(kDataPrefixes) / sizeof(kDataPrefixes[0]); i++) {
            size_t pLen = strlen(kDataPrefixes[i]);
            if (strncmp(filePath, kDataPrefixes[i], pLen) == 0 &&
                (filePath[pLen] == '/' || filePath[pLen] == '\0')) {
                return true;
            }
        }
    }
    return false;
}

bool DiskPathMatchesMountForTest(const char *filePath, const char *mountPath) {
    if (!filePath || !mountPath) return false;
    char normMount[1024] = {0};
    size_t len = normalizeMountPrefix(mountPath, normMount, sizeof(normMount));
    return pathMatchesMount(filePath, normMount, len);
}

static void inspectPidOpenFilesOnMount(
    pid_t pid,
    const char *normMount,
    size_t mountLen,
    DiskFileBlocker *outList,
    int maxCount,
    int maxPerPid,
    int *ioPopulated,
    int *ioTotalFound
) {
    if (pid <= 0 || pid == getpid() || !outList || !ioPopulated) {
        return;
    }

    char procNameBuf[128] = {0};
    uint64_t procStartTimeSec = 0;
    uint32_t procStartTimeUsec = 0;
    bool fetchedProcInfo = false;
    int pidAdded = 0;

    // 1. Check process current working directory (PROC_PIDVNODEPATHINFO)
    struct proc_vnodepathinfo vpi;
    memset(&vpi, 0, sizeof(vpi));
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, (int)sizeof(vpi)) == (int)sizeof(vpi)) {
        vpi.pvi_cdir.vip_path[MAXPATHLEN - 1] = '\0';
        const char *cwdPath = vpi.pvi_cdir.vip_path;
        if (pathMatchesMount(cwdPath, normMount, mountLen)) {
            if (ioTotalFound) (*ioTotalFound)++;
            if (*ioPopulated < maxCount && (maxPerPid <= 0 || pidAdded < maxPerPid)) {
                struct proc_bsdinfo bsd;
                memset(&bsd, 0, sizeof(bsd));
                if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, (int)sizeof(bsd)) == (int)sizeof(bsd)) {
                    procStartTimeSec = (uint64_t)bsd.pbi_start_tvsec;
                    procStartTimeUsec = (uint32_t)bsd.pbi_start_tvusec;
                    const char *bestName = (bsd.pbi_name[0] != '\0') ? bsd.pbi_name : bsd.pbi_comm;
                    if (bestName && bestName[0] != '\0') {
                        strlcpy(procNameBuf, bestName, sizeof(procNameBuf));
                    }
                }
                if (procNameBuf[0] == '\0') {
                    if (proc_name(pid, procNameBuf, sizeof(procNameBuf) - 1) <= 0 || procNameBuf[0] == '\0') {
                        snprintf(procNameBuf, sizeof(procNameBuf), "pid-%d", (int)pid);
                    }
                }
                fetchedProcInfo = true;

                DiskFileBlocker *entry = &outList[*ioPopulated];
                memset(entry, 0, sizeof(DiskFileBlocker));
                entry->pid = (int32_t)pid;
                strlcpy(entry->processName, procNameBuf, sizeof(entry->processName));
                strlcpy(entry->filePath, cwdPath, sizeof(entry->filePath));
                entry->fd = -1;
                entry->startTimeSec = procStartTimeSec;
                entry->startTimeUsec = procStartTimeUsec;
                entry->isCwd = true;
                (*ioPopulated)++;
                pidAdded++;
            }
        }
    }

    // 2. Inspect open file descriptors (with 25% resize headroom against concurrent open())
    int numFdsBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (numFdsBytes <= 0) return;

    int baseFdCount = numFdsBytes / (int)sizeof(struct proc_fdinfo);
    if (baseFdCount <= 0) return;
    int fdCount = baseFdCount + (baseFdCount / 4) + 16;

    struct proc_fdinfo stackFdList[128];
    struct proc_fdinfo *fdList = stackFdList;
    if ((size_t)fdCount > 128) {
        fdList = (struct proc_fdinfo *)calloc((size_t)fdCount, sizeof(struct proc_fdinfo));
        if (!fdList) return;
    }

    int readFdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fdList, (int)(fdCount * sizeof(struct proc_fdinfo)));
    int actualFds = (readFdBytes > 0) ? (readFdBytes / (int)sizeof(struct proc_fdinfo)) : 0;

    for (int j = 0; j < actualFds; j++) {
        if (fdList[j].proc_fdtype != PROX_FDTYPE_VNODE) continue;

        struct vnode_fdinfowithpath vnodeInfo;
        memset(&vnodeInfo, 0, sizeof(vnodeInfo));
        int vnodeRet = proc_pidfdinfo(pid, fdList[j].proc_fd, PROC_PIDFDVNODEPATHINFO, &vnodeInfo, sizeof(vnodeInfo));
        if (vnodeRet < (int)sizeof(vnodeInfo)) continue;

        vnodeInfo.pvip.vip_path[MAXPATHLEN - 1] = '\0';
        const char *filePath = vnodeInfo.pvip.vip_path;
        if (!pathMatchesMount(filePath, normMount, mountLen)) continue;

        if (ioTotalFound) (*ioTotalFound)++;
        if (*ioPopulated >= maxCount) continue;
        if (maxPerPid > 0 && pidAdded >= maxPerPid) continue;

        if (!fetchedProcInfo) {
            struct proc_bsdinfo bsd;
            memset(&bsd, 0, sizeof(bsd));
            if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, (int)sizeof(bsd)) == (int)sizeof(bsd)) {
                procStartTimeSec = (uint64_t)bsd.pbi_start_tvsec;
                procStartTimeUsec = (uint32_t)bsd.pbi_start_tvusec;
                const char *bestName = (bsd.pbi_name[0] != '\0') ? bsd.pbi_name : bsd.pbi_comm;
                if (bestName && bestName[0] != '\0') {
                    strlcpy(procNameBuf, bestName, sizeof(procNameBuf));
                }
            }
            if (procNameBuf[0] == '\0') {
                if (proc_name(pid, procNameBuf, sizeof(procNameBuf) - 1) <= 0 || procNameBuf[0] == '\0') {
                    snprintf(procNameBuf, sizeof(procNameBuf), "pid-%d", (int)pid);
                }
            }
            fetchedProcInfo = true;
        }

        DiskFileBlocker *entry = &outList[*ioPopulated];
        memset(entry, 0, sizeof(DiskFileBlocker));
        entry->pid = (int32_t)pid;
        strlcpy(entry->processName, procNameBuf, sizeof(entry->processName));
        strlcpy(entry->filePath, filePath, sizeof(entry->filePath));
        entry->fd = fdList[j].proc_fd;
        entry->startTimeSec = procStartTimeSec;
        entry->startTimeUsec = procStartTimeUsec;
        entry->isCwd = false;
        (*ioPopulated)++;
        pidAdded++;
    }

    if (fdList != stackFdList) free(fdList);
}

int DiskListOpenFileBlockersEx(const char *mountPath, DiskFileBlocker *outList, int maxCount, int *outTotalFound) {
    if (outTotalFound) *outTotalFound = 0;
    if (!mountPath || mountPath[0] == '\0' || !outList || maxCount <= 0) return 0;

    char normMount[1024] = {0};
    size_t mountLen = normalizeMountPrefix(mountPath, normMount, sizeof(normMount));
    if (mountLen == 0) return 0;

    pid_t stackPids[1024];
    pid_t *pids = NULL;
    pid_t *heapPids = NULL;
    int pidCount = listAllSystemPids(stackPids, 1024, &pids, &heapPids);
    if (pidCount <= 0 || !pids) return 0;

    int populated = 0;
    int totalFound = 0;

    // Cap to 8 entries per PID so one heavy process never starves visibility of other blocking PIDs
    for (int i = 0; i < pidCount; i++) {
        inspectPidOpenFilesOnMount(pids[i], normMount, mountLen, outList, maxCount, 8, &populated, &totalFound);
        if (populated >= maxCount && !outTotalFound) break;
    }

    if (outTotalFound) *outTotalFound = totalFound;
    if (heapPids) free(heapPids);
    return populated;
}

int DiskListOpenFileBlockers(const char *mountPath, DiskFileBlocker *outList, int maxCount) {
    return DiskListOpenFileBlockersEx(mountPath, outList, maxCount, NULL);
}

int DiskListProcessOpenFilesOnMount(pid_t pid, const char *mountPath, DiskFileBlocker *outList, int maxCount) {
    if (pid <= 0 || !mountPath || mountPath[0] == '\0' || !outList || maxCount <= 0) return 0;

    char normMount[1024] = {0};
    size_t mountLen = normalizeMountPrefix(mountPath, normMount, sizeof(normMount));
    if (mountLen == 0) return 0;

    int populated = 0;
    inspectPidOpenFilesOnMount(pid, normMount, mountLen, outList, maxCount, 0, &populated, NULL);
    return populated;
}

// ============================================================================
// MARK: - Process Identity & Priority Control (PROC-03)
// ============================================================================

static bool verifyProcessBsdInfo(
    pid_t pid,
    const char *expectedName,
    bool requireCurrentUid,
    bool *outIsZombie,
    struct proc_bsdinfo *outBsd
) {
    if (outIsZombie) *outIsZombie = false;
    if (pid <= 100 || pid == getpid()) return false;

    struct proc_bsdinfo bsd;
    memset(&bsd, 0, sizeof(bsd));
    int ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, (int)sizeof(bsd));
    if (ret != (int)sizeof(bsd)) return false;

    if (bsd.pbi_status == 5 /* SZOMB */) {
        if (outIsZombie) *outIsZombie = true;
        return false;
    }
    if (requireCurrentUid && getuid() != 0 && bsd.pbi_uid != getuid()) {
        return false;
    }
    if (expectedName && expectedName[0] != '\0') {
        if (bsd.pbi_name[0] != '\0') {
            if (strcmp(bsd.pbi_name, expectedName) != 0) {
                return false;
            }
        } else if (strncmp(bsd.pbi_comm, expectedName, MAXCOMLEN) != 0) {
            return false;
        }
    }
    if (outBsd) {
        *outBsd = bsd;
    }
    return true;
}

bool DiskVerifyProcessForSignal(pid_t pid, const char *expectedName, bool requireCurrentUid, bool *outIsZombie) {
    return verifyProcessBsdInfo(pid, expectedName, requireCurrentUid, outIsZombie, NULL);
}

bool DiskVerifyBlockerForTerminationEx(
    pid_t pid,
    uint64_t expectedStartTimeSec,
    uint32_t expectedStartTimeUsec,
    const char *expectedName,
    const char *mountPath,
    bool *outIsZombie
) {
    struct proc_bsdinfo bsd;
    if (!verifyProcessBsdInfo(pid, expectedName, true, outIsZombie, &bsd)) {
        return false;
    }

    if (bsd.pbi_uid < 501) {
        return false;
    }
    if (expectedStartTimeSec == 0 || (uint64_t)bsd.pbi_start_tvsec != expectedStartTimeSec) {
        return false;
    }
    if (expectedStartTimeUsec > 0 && (uint32_t)bsd.pbi_start_tvusec != expectedStartTimeUsec) {
        return false;
    }
    if (mountPath && mountPath[0] != '\0') {
        DiskFileBlocker tmp;
        if (DiskListProcessOpenFilesOnMount(pid, mountPath, &tmp, 1) <= 0) {
            return false;
        }
    }
    return true;
}

bool DiskVerifyBlockerForTermination(
    pid_t pid,
    uint64_t expectedStartTimeSec,
    const char *expectedName,
    const char *mountPath,
    bool *outIsZombie
) {
    return DiskVerifyBlockerForTerminationEx(pid, expectedStartTimeSec, 0, expectedName, mountPath, outIsZombie);
}

bool DiskIsSafeUserSpaceProcess(pid_t pid) {
    if (pid <= 100 || pid == getpid()) return false;
    struct proc_bsdinfo bsd;
    memset(&bsd, 0, sizeof(bsd));
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, (int)sizeof(bsd)) != (int)sizeof(bsd)) {
        return false;
    }
    if (bsd.pbi_uid < 501) return false;
    if (getuid() != 0 && bsd.pbi_uid != getuid()) return false;

    char execPath[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(pid, execPath, sizeof(execPath)) <= 0) return false;
    if (strncmp(execPath, "/System/", 8) == 0 ||
        strncmp(execPath, "/Library/Apple/", 15) == 0 ||
        strncmp(execPath, "/usr/bin/", 9) == 0 ||
        strncmp(execPath, "/bin/", 5) == 0 ||
        strncmp(execPath, "/usr/sbin/", 10) == 0 ||
        strncmp(execPath, "/usr/libexec/", 13) == 0 ||
        strncmp(execPath, "/sbin/", 6) == 0) {
        return false;
    }
    return true;
}

int DiskThrottleProcess(pid_t pid, bool enable, int *outMode) {
    if (outMode) *outMode = 0;
    if (pid <= 0) return -EINVAL;

    // On Darwin XNU, PRIO_DARWIN_BG on another PID requires root (geteuid() == 0);
    // self PID or root can use full Darwin background I/O & CPU throttling (mode = 2).
    if (geteuid() == 0 || pid == getpid()) {
        int res = setpriority(PRIO_DARWIN_PROCESS, (id_t)pid, enable ? PRIO_DARWIN_BG : 0);
        if (res == 0) {
            if (outMode) *outMode = 2;
            return 0;
        }
        if (pid == getpid() && setpriority(PRIO_DARWIN_THREAD, 0, enable ? PRIO_DARWIN_BG : 0) == 0) {
            if (outMode) *outMode = 2;
            return 0;
        }
        if (geteuid() == 0) {
            return -errno;
        }
    }

    // Unprivileged fallback for same-UID user processes: lower CPU scheduling priority (nice +20, mode = 1)
    int niceVal = enable ? 20 : 0;
    if (setpriority(PRIO_PROCESS, (id_t)pid, niceVal) == 0) {
        if (outMode) *outMode = 1;
        return 0;
    }
    return -errno;
}

int DiskSetProcessBackgroundIoPriority(pid_t pid, bool enable) {
    int mode = 0;
    return DiskThrottleProcess(pid, enable, &mode);
}

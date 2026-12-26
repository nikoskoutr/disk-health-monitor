// ============================================================================
// File: DiskPowerHidBridge.c
// Module: Layer 1 (C11 / Power Session & Apple Silicon HID Thermal Bridge)
// Purpose: Dark Wake detection via CoreGraphics session dictionary and
//          Apple Silicon NAND die temperature fallback via IOHIDEventSystem.
// Concurrency: Thread-safe via pthread_once_t and pthread_mutex_t.
// ============================================================================

#define _GNU_SOURCE
#include "DiskHealthBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <pthread.h>
#include <string.h>
#include <time.h>

// ============================================================================
// MARK: - Dark Wake / Display Sleep Power State (PWR-01)
// ============================================================================

typedef uint32_t (*CGMainDisplayIDFn)(void);
typedef int (*CGDisplayIsAsleepFn)(uint32_t);
static CGMainDisplayIDFn sCgMainDisplayIdFn = NULL;
static CGDisplayIsAsleepFn sCgDisplayIsAsleepFn = NULL;
static pthread_once_t sDarkWakeResolveOnce = PTHREAD_ONCE_INIT;

static void resolveDarkWakeSymbolsOnce(void) {
    sCgMainDisplayIdFn = (CGMainDisplayIDFn)dlsym(RTLD_DEFAULT, "CGMainDisplayID");
    sCgDisplayIsAsleepFn = (CGDisplayIsAsleepFn)dlsym(RTLD_DEFAULT, "CGDisplayIsAsleep");
}

int DiskIsDarkWakeActive(void) {
    pthread_once(&sDarkWakeResolveOnce, resolveDarkWakeSymbolsOnce);

    // 1. Inspect IOPMrootDomain "Wake Type" for explicit DarkWake / Maintenance power state
    io_service_t rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (rootDomain != 0) {
        CFTypeRef wakeTypeRef = IORegistryEntryCreateCFProperty(rootDomain, CFSTR("Wake Type"), kCFAllocatorDefault, 0);
        if (wakeTypeRef) {
            bool isExplicitDarkWake = false;
            if (CFGetTypeID(wakeTypeRef) == CFStringGetTypeID()) {
                char wtBuf[128] = {0};
                if (CFStringGetCString((CFStringRef)wakeTypeRef, wtBuf, sizeof(wtBuf), kCFStringEncodingUTF8)) {
                    if (strstr(wtBuf, "DarkWake") != NULL || strstr(wtBuf, "Maintenance") != NULL) {
                        isExplicitDarkWake = true;
                    }
                }
            }
            CFRelease(wakeTypeRef);
            if (isExplicitDarkWake) {
                IOObjectRelease(rootDomain);
                return 1;
            }
        }
        IOObjectRelease(rootDomain);
    }

    // 2. Inspect IODisplayWrangler IOPowerManagement CurrentPowerState (< 4 indicates display asleep)
    io_service_t wrangler = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"));
    if (wrangler != 0) {
        CFTypeRef pmRef = IORegistryEntryCreateCFProperty(wrangler, CFSTR("IOPowerManagement"), kCFAllocatorDefault, 0);
        IOObjectRelease(wrangler);
        if (pmRef) {
            int asleep = 0;
            if (CFGetTypeID(pmRef) == CFDictionaryGetTypeID()) {
                CFTypeRef stateRef = CFDictionaryGetValue((CFDictionaryRef)pmRef, CFSTR("CurrentPowerState"));
                if (stateRef && CFGetTypeID(stateRef) == CFNumberGetTypeID()) {
                    int32_t pwrState = 4;
                    if (CFNumberGetValue((CFNumberRef)stateRef, kCFNumberSInt32Type, &pwrState)) {
                        if (pwrState < 4) asleep = 1;
                    }
                }
            }
            CFRelease(pmRef);
            return asleep;
        }
    }

    // 3. Fallback to CoreGraphics display sleep query (unaffected by Fast User Switching)
    if (sCgMainDisplayIdFn && sCgDisplayIsAsleepFn) {
        uint32_t mainId = sCgMainDisplayIdFn();
        if (mainId != 0 && sCgDisplayIsAsleepFn(mainId) != 0) {
            return 1;
        }
    }
    return 0;
}

// ============================================================================
// MARK: - Apple Silicon Storage Die Temperature (IOHIDEventSystem Fallback)
// ============================================================================

typedef void* (*IOHIDCreateFunc)(CFAllocatorRef);
typedef void (*IOHIDSetMatchingFunc)(void*, CFDictionaryRef);
typedef CFArrayRef (*IOHIDCopyServicesFunc)(void*);
typedef CFTypeRef (*IOHIDCopyPropertyFunc)(void*, CFStringRef);
typedef void* (*IOHIDCopyEventFunc)(void*, uint32_t, void*, uint32_t);
typedef double (*IOHIDGetFloatFunc)(void*, uint32_t);

static IOHIDCreateFunc sHidCreate = NULL;
static IOHIDSetMatchingFunc sHidSetMatching = NULL;
static IOHIDCopyServicesFunc sHidCopyServices = NULL;
static IOHIDCopyPropertyFunc sHidCopyProperty = NULL;
static IOHIDCopyEventFunc sHidCopyEvent = NULL;
static IOHIDGetFloatFunc sHidGetFloat = NULL;
static pthread_once_t sHidResolveOnce = PTHREAD_ONCE_INIT;
static pthread_mutex_t sHidCacheMutex = PTHREAD_MUTEX_INITIALIZER;
static uint64_t sLastHidSampleTimeNs = 0;
static int32_t sCachedHidDieTemp = 0; // >0: valid C; -1: unavailable (60s); -2: transient client error (10s)

static void resolveHidSymbolsOnce(void) {
    sHidCreate = (IOHIDCreateFunc)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCreateSimpleClient");
    if (!sHidCreate) {
        sHidCreate = (IOHIDCreateFunc)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCreate");
    }
    sHidSetMatching = (IOHIDSetMatchingFunc)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientSetMatching");
    sHidCopyServices = (IOHIDCopyServicesFunc)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCopyServices");
    sHidCopyProperty = (IOHIDCopyPropertyFunc)dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyProperty");
    sHidCopyEvent = (IOHIDCopyEventFunc)dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyEvent");
    sHidGetFloat = (IOHIDGetFloatFunc)dlsym(RTLD_DEFAULT, "IOHIDEventGetFloatValue");
}

int32_t DiskReadAppleSiliconStorageDieTemperature(void) {
    pthread_once(&sHidResolveOnce, resolveHidSymbolsOnce);
    if (!sHidCreate || !sHidCopyServices || !sHidCopyProperty || !sHidCopyEvent || !sHidGetFloat) {
        return 0;
    }

    uint64_t nowNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const uint64_t kPositiveTtlNs = 5000000000ULL;    // 5s cache for valid readings
    const uint64_t kTransientTtlNs = 10000000000ULL;  // 10s retry on transient client creation failure
    const uint64_t kNegativeTtlNs = 60000000000ULL;   // 60s negative cache on Intel/VMs

    pthread_mutex_lock(&sHidCacheMutex);
    if (sLastHidSampleTimeNs > 0 && nowNs >= sLastHidSampleTimeNs) {
        uint64_t elapsed = nowNs - sLastHidSampleTimeNs;
        if (sCachedHidDieTemp > 0 && elapsed < kPositiveTtlNs) {
            int32_t cached = sCachedHidDieTemp;
            pthread_mutex_unlock(&sHidCacheMutex);
            return cached;
        }
        if (sCachedHidDieTemp == -2 && elapsed < kTransientTtlNs) {
            pthread_mutex_unlock(&sHidCacheMutex);
            return 0;
        }
        if (sCachedHidDieTemp == -1 && elapsed < kNegativeTtlNs) {
            pthread_mutex_unlock(&sHidCacheMutex);
            return 0;
        }
    }
    pthread_mutex_unlock(&sHidCacheMutex);

    int32_t maxTemp = 0;
    bool clientCreated = false;
    void *client = sHidCreate(kCFAllocatorDefault);
    if (client) {
        clientCreated = true;
        int page = 0xFF00, usage = 0x0005;
        CFNumberRef numPage = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
        CFNumberRef numUsage = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
        if (numPage && numUsage && sHidSetMatching) {
            const void *keys[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
            const void *vals[2] = { numPage, numUsage };
            CFDictionaryRef matching = CFDictionaryCreate(
                kCFAllocatorDefault, keys, vals, 2,
                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks
            );
            if (matching) {
                sHidSetMatching(client, matching);
                CFRelease(matching);
            }
        }
        if (numPage) CFRelease(numPage);
        if (numUsage) CFRelease(numUsage);

        CFArrayRef services = sHidCopyServices(client);
        if (services) {
            CFIndex count = CFArrayGetCount(services);
            for (CFIndex i = 0; i < count; i++) {
                void *service = (void *)CFArrayGetValueAtIndex(services, i);
                CFTypeRef prop = sHidCopyProperty(service, CFSTR("Product"));
                if (!prop) continue;
                if (CFGetTypeID(prop) == CFStringGetTypeID()) {
                    char buf[128] = {0};
                    if (CFStringGetCString((CFStringRef)prop, buf, sizeof(buf), kCFStringEncodingUTF8)) {
                        // Match Apple Silicon storage thermal sensors specifically (avoid generic HID peripherals)
                        if (strncmp(buf, "NAND", 4) == 0 ||
                            strstr(buf, "NAND CH") != NULL ||
                            strncmp(buf, "AppleStorage", 12) == 0 ||
                            strncmp(buf, "SSD ", 4) == 0) {
                            void *event = sHidCopyEvent(service, 15U /* kIOHIDEventTypeTemperature */, NULL, 0U);
                            if (event) {
                                double t = sHidGetFloat(event, 15U << 16);
                                CFRelease(event);
                                if (t > 0.0 && t < 150.0) {
                                    int32_t rounded = (int32_t)(t + 0.5);
                                    if (rounded > maxTemp) maxTemp = rounded;
                                }
                            }
                        }
                    }
                }
                CFRelease(prop);
            }
            CFRelease(services);
        }
        CFRelease(client);
    }

    pthread_mutex_lock(&sHidCacheMutex);
    sCachedHidDieTemp = (maxTemp > 0) ? maxTemp : (clientCreated ? -1 : -2);
    sLastHidSampleTimeNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_mutex_unlock(&sHidCacheMutex);

    return maxTemp;
}

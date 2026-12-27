#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_CACHE="${ROOT_DIR}/.build-cache"
TEST_SANDBOX_DIR="${BUILD_CACHE}/test-sandbox"

OPT_SANITIZE=false
SWIFT_FILTER=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --sanitize)
            OPT_SANITIZE=true
            shift
            ;;
        --filter)
            SWIFT_FILTER="${2:-}"
            shift 2
            ;;
        --filter=*)
            SWIFT_FILTER="${1#--filter=}"
            shift
            ;;
        *)
            echo "❌ Unknown test runner option: $1" >&2
            exit 64
            ;;
    esac
done

mkdir -p "${BUILD_CACHE}"
rm -rf "${TEST_SANDBOX_DIR}"
mkdir -p "${TEST_SANDBOX_DIR}/config" "${TEST_SANDBOX_DIR}/logs"
trap 'rm -rf "${TEST_SANDBOX_DIR}"' EXIT

export TMPDIR="${BUILD_CACHE}"
export DISK_HEALTH_CONFIG_DIR="${TEST_SANDBOX_DIR}/config"
export DISK_HEALTH_LOGS_DIR="${TEST_SANDBOX_DIR}/logs"

echo "================================================================================"
echo "🧪 RUNNING DISK HEALTH MONITOR TEST SUITE"
if [[ "${OPT_SANITIZE}" == "true" ]]; then
    echo "   Mode: AddressSanitizer + UndefinedBehaviorSanitizer (--sanitize)"
fi
echo "================================================================================"

# 1. Test DiskHealthBridge C Unit Tests
echo "--- [1/5] Building & Running test_disk_health_bridge (C/IOKit Unit Tests) ---"
C_TEST_FLAGS=(-std=c11 -O2 -Wall -Wextra -Werror=implicit-function-declaration -Wshadow -fstack-protector-strong)
if [[ "${OPT_SANITIZE}" == "true" ]]; then
    C_TEST_FLAGS+=(-g -fno-omit-frame-pointer -fsanitize=address,undefined)
fi

TEST_BRIDGE_OBJECTS=()
while IFS= read -r -d '' c_file; do
    obj_path="${BUILD_CACHE}/$(basename "${c_file%.c}")_test.o"
    clang "${C_TEST_FLAGS[@]}" -c "${c_file}" -o "${obj_path}"
    TEST_BRIDGE_OBJECTS+=("${obj_path}")
done < <(find "${ROOT_DIR}/src/bridge" -maxdepth 1 -name "*.c" -print0 | sort -z)

clang "${C_TEST_FLAGS[@]}" -I"${ROOT_DIR}/src/bridge" -I"${ROOT_DIR}" \
    "${SCRIPT_DIR}/test_disk_health_bridge.c" \
    "${TEST_BRIDGE_OBJECTS[@]}" \
    -framework IOKit -framework CoreFoundation \
    -o "${BUILD_CACHE}/test_disk_health_bridge"
"${BUILD_CACHE}/test_disk_health_bridge"
echo "✅ test_disk_health_bridge passed!"

# 2. Test Modular Swift Core Logic & Health Evaluation Engine Unit Tests
echo "--- [2/5] Building & Running tests/swift/*.swift (Modular Swift Unit Tests) ---"
# Rebuild plain C bridge objects if --sanitize added ASan symbols not linked into Swift test binary
if [[ "${OPT_SANITIZE}" == "true" ]]; then
    TEST_BRIDGE_OBJECTS=()
    while IFS= read -r -d '' c_file; do
        obj_path="${BUILD_CACHE}/$(basename "${c_file%.c}")_test.o"
        clang -std=c11 -O2 -Wall -Wextra -Werror=implicit-function-declaration -Wshadow -fstack-protector-strong -c "${c_file}" -o "${obj_path}"
        TEST_BRIDGE_OBJECTS+=("${obj_path}")
    done < <(find "${ROOT_DIR}/src/bridge" -maxdepth 1 -name "*.c" -print0 | sort -z)
fi

TEST_SWIFT_SOURCES=()
while IFS= read -r -d '' file; do
    if [[ "$(basename "$file")" != "main.swift" ]]; then
        TEST_SWIFT_SOURCES+=("$file")
    fi
done < <(find "${ROOT_DIR}/src" -name "*.swift" -print0 | sort -z)

MODULAR_TESTS=()
while IFS= read -r -d '' file; do
    MODULAR_TESTS+=("$file")
done < <(find "${SCRIPT_DIR}/swift" -name "*.swift" -print0 | sort -z)

swiftc -DTESTING -O -whole-module-optimization -strict-concurrency=targeted -Xlinker -dead_strip \
    -module-cache-path "${BUILD_CACHE}/ModuleCache" \
    -import-objc-header "${ROOT_DIR}/src/bridge/DiskHealthBridge.h" \
    "${TEST_SWIFT_SOURCES[@]}" \
    "${MODULAR_TESTS[@]}" \
    "${TEST_BRIDGE_OBJECTS[@]}" \
    -framework Cocoa \
    -framework SwiftUI \
    -framework IOKit \
    -framework CoreFoundation \
    -framework UserNotifications \
    -framework Security \
    -framework LocalAuthentication \
    -framework DiskArbitration \
    -framework Network \
    -o "${BUILD_CACHE}/test_core_logic"

if [[ -n "${SWIFT_FILTER}" ]]; then
    "${BUILD_CACHE}/test_core_logic" --filter "${SWIFT_FILTER}"
else
    "${BUILD_CACHE}/test_core_logic"
fi
rm -f "${TEST_BRIDGE_OBJECTS[@]}"

# 3. Test CLI binary commands
echo "--- [3/5] Testing CLI Binary Options ---"
NEEDS_REBUILD=false
if [[ ! -x "${ROOT_DIR}/disk-health" ]]; then
    NEEDS_REBUILD=true
elif [[ -n "$(find "${ROOT_DIR}/src" -type f -newer "${ROOT_DIR}/DiskHealthMonitor.app/Contents/MacOS/DiskHealthMonitor" 2>/dev/null | head -n 1)" ]]; then
    NEEDS_REBUILD=true
fi
if [[ "${NEEDS_REBUILD}" == "true" ]]; then
    echo "  [INFO] Building fresh disk-health binary for CLI integration tests..."
    CI=1 "${ROOT_DIR}/build_and_install.sh" > /dev/null
fi
"${ROOT_DIR}/disk-health" --help > /dev/null
echo "  [OK] disk-health --help"

VERSION_OUTPUT="$("${ROOT_DIR}/disk-health" --version)"
if echo "${VERSION_OUTPUT}" | grep -q "Universal Disk Health Monitor" && (echo "${VERSION_OUTPUT}" | grep -q -E "arm64|x86_64"); then
    echo "  [OK] disk-health --version (${VERSION_OUTPUT})"
else
    echo "  [FAIL] disk-health --version failed or missing architecture label: ${VERSION_OUTPUT}"
    exit 1
fi

"${ROOT_DIR}/disk-health" -v > /dev/null
echo "  [OK] disk-health -v"

"${ROOT_DIR}/disk-health" --list-disks > /dev/null
"${ROOT_DIR}/disk-health" --list-disks --format json | grep -q "bsdName"
echo "  [OK] disk-health --list-disks (text & --format json)"

"${ROOT_DIR}/disk-health" --validate-config > /dev/null
echo "  [OK] disk-health --validate-config"

"${ROOT_DIR}/disk-health" --history --since 24h > /dev/null
"${ROOT_DIR}/disk-health" --history --since 7d --format json > /dev/null
echo "  [OK] disk-health --history (--since 24h / 7d json)"

"${ROOT_DIR}/disk-health" --audit-log --format json > /dev/null
echo "  [OK] disk-health --audit-log --format json"

"${ROOT_DIR}/disk-health" --snooze TEST_CLI_DRV DISK_SPACE_WARNING 4 > /dev/null
"${ROOT_DIR}/disk-health" --acknowledge TEST_CLI_DRV MEDIA_ERRORS 1 > /dev/null
echo "  [OK] disk-health --snooze & --acknowledge"

"${ROOT_DIR}/disk-health" --list-rules > "${BUILD_CACHE}/list_rules_output.txt"
if grep -q "DECLARATIVE AUTOMATION RULES" "${BUILD_CACHE}/list_rules_output.txt"; then
    echo "  [OK] disk-health --list-rules"
else
    echo "  [FAIL] disk-health --list-rules failed"
    cat "${BUILD_CACHE}/list_rules_output.txt"
    exit 1
fi

"${ROOT_DIR}/disk-health" --simulate-rule 1 > "${BUILD_CACHE}/sim_rule_output.txt"
if grep -q "AUTOMATION RULE DRY-RUN SIMULATION" "${BUILD_CACHE}/sim_rule_output.txt" && grep -q "DRY_RUN" "${BUILD_CACHE}/sim_rule_output.txt"; then
    echo "  [OK] disk-health --simulate-rule 1"
else
    echo "  [FAIL] disk-health --simulate-rule 1 failed"
    cat "${BUILD_CACHE}/sim_rule_output.txt"
    exit 1
fi

"${ROOT_DIR}/disk-health" --top-io > "${BUILD_CACHE}/top_io_output.txt"
if grep -q "TOP ACTIVE DISK I/O PROCESSES" "${BUILD_CACHE}/top_io_output.txt"; then
    echo "  [OK] disk-health --top-io"
else
    echo "  [FAIL] disk-health --top-io failed"
    cat "${BUILD_CACHE}/top_io_output.txt"
    exit 1
fi

"${ROOT_DIR}/disk-health" --who-blocks / > "${BUILD_CACHE}/who_blocks_output.txt"
if grep -q "OPEN FILE BLOCKERS ON '/'" "${BUILD_CACHE}/who_blocks_output.txt"; then
    echo "  [OK] disk-health --who-blocks /"
else
    echo "  [FAIL] disk-health --who-blocks / failed"
    cat "${BUILD_CACHE}/who_blocks_output.txt"
    exit 1
fi

"${ROOT_DIR}/disk-health" --snapshots / > "${BUILD_CACHE}/snapshots_output.txt"
if grep -q "APFS LOCAL SNAPSHOTS ON '/'" "${BUILD_CACHE}/snapshots_output.txt"; then
    echo "  [OK] disk-health --snapshots /"
else
    echo "  [FAIL] disk-health --snapshots / failed"
    cat "${BUILD_CACHE}/snapshots_output.txt"
    exit 1
fi

"${ROOT_DIR}/disk-health" --container-info > "${BUILD_CACHE}/container_info_output.txt"
if grep -q "APFS CONTAINER SPACE-SHARING" "${BUILD_CACHE}/container_info_output.txt"; then
    echo "  [OK] disk-health --container-info"
else
    echo "  [FAIL] disk-health --container-info failed"
    cat "${BUILD_CACHE}/container_info_output.txt"
    exit 1
fi

"${ROOT_DIR}/disk-health" --pre-sleep-shield status > "${BUILD_CACHE}/pre_sleep_shield_output.txt"
if grep -q "PRE-SLEEP EXTERNAL DRIVE SHIELD" "${BUILD_CACHE}/pre_sleep_shield_output.txt"; then
    echo "  [OK] disk-health --pre-sleep-shield status"
else
    echo "  [FAIL] disk-health --pre-sleep-shield status failed"
    cat "${BUILD_CACHE}/pre_sleep_shield_output.txt"
    exit 1
fi

set +e
"${ROOT_DIR}/disk-health" --status > "${BUILD_CACHE}/status_output.txt"
STATUS_EXIT=$?
set -e
if [[ ${STATUS_EXIT} -le 2 ]] && grep -q "DISK HEALTH MONITOR" "${BUILD_CACHE}/status_output.txt"; then
    echo "  [OK] disk-health --status (exit code: ${STATUS_EXIT})"
else
    echo "  [FAIL] disk-health --status failed or crashed with exit code ${STATUS_EXIT}"
    cat "${BUILD_CACHE}/status_output.txt"
    exit 1
fi

set +e
QUIET_OUT="$("${ROOT_DIR}/disk-health" --status --quiet)"
QUIET_EXIT=$?
set -e
if [[ ${QUIET_EXIT} -le 2 ]] && [[ -z "${QUIET_OUT}" ]]; then
    echo "  [OK] disk-health --status --quiet (silent stdout, exit code: ${QUIET_EXIT})"
else
    echo "  [FAIL] disk-health --status --quiet produced output or bad exit (${QUIET_EXIT})"
    exit 1
fi

set +e
"${ROOT_DIR}/disk-health" --json > "${BUILD_CACHE}/json_output.txt"
JSON_EXIT=$?
set -e
if [[ ${JSON_EXIT} -le 2 ]] && grep -q "overallSeverity" "${BUILD_CACHE}/json_output.txt"; then
    echo "  [OK] disk-health --json (exit code: ${JSON_EXIT})"
else
    echo "  [FAIL] disk-health --json failed or crashed with exit code ${JSON_EXIT}"
    cat "${BUILD_CACHE}/json_output.txt"
    exit 1
fi

set +e
"${ROOT_DIR}/disk-health" --volume / --status > "${BUILD_CACHE}/vol_status_output.txt"
VOL_EXIT=$?
set -e
if [[ ${VOL_EXIT} -le 2 ]] && grep -q "DISK HEALTH MONITOR" "${BUILD_CACHE}/vol_status_output.txt"; then
    echo "  [OK] disk-health --volume / --status (exit code: ${VOL_EXIT})"
else
    echo "  [FAIL] disk-health --volume / --status failed or crashed with exit code ${VOL_EXIT}"
    cat "${BUILD_CACHE}/vol_status_output.txt"
    exit 1
fi

# Verify uniform exit(64) EX_USAGE on missing flag values, unknown options, and stray positional arguments
set +e
"${ROOT_DIR}/disk-health" --volume --status > /dev/null 2>&1
MISSING_VOL_FLAG_EXIT=$?
"${ROOT_DIR}/disk-health" --volume > /dev/null 2>&1
MISSING_VOL_END_EXIT=$?
"${ROOT_DIR}/disk-health" --device --check > /dev/null 2>&1
MISSING_DEV_FLAG_EXIT=$?
"${ROOT_DIR}/disk-health" --device > /dev/null 2>&1
MISSING_DEV_END_EXIT=$?
"${ROOT_DIR}/disk-health" --not-a-real-flag > /dev/null 2>&1
UNKNOWN_FLAG_EXIT=$?
"${ROOT_DIR}/disk-health" unexpected_positional > /dev/null 2>&1
STRAY_ARG_EXIT=$?
set -e
if [[ ${MISSING_VOL_FLAG_EXIT} -eq 64 ]] && [[ ${MISSING_VOL_END_EXIT} -eq 64 ]] && \
   [[ ${MISSING_DEV_FLAG_EXIT} -eq 64 ]] && [[ ${MISSING_DEV_END_EXIT} -eq 64 ]] && \
   [[ ${UNKNOWN_FLAG_EXIT} -eq 64 ]] && [[ ${STRAY_ARG_EXIT} -eq 64 ]]; then
    echo "  [OK] disk-health rejects missing values, unknown flags, and stray args with exit 64"
else
    echo "  [FAIL] Expected exit 64, got vol=(${MISSING_VOL_FLAG_EXIT},${MISSING_VOL_END_EXIT}) dev=(${MISSING_DEV_FLAG_EXIT},${MISSING_DEV_END_EXIT}) unk=${UNKNOWN_FLAG_EXIT} stray=${STRAY_ARG_EXIT}"
    exit 1
fi

set +e
"${ROOT_DIR}/disk-health" --check --no-alerts > "${BUILD_CACHE}/check_output.txt"
CHECK_EXIT=$?
set -e
if [[ ${CHECK_EXIT} -le 2 ]] && grep -q "DISK HEALTH MONITOR" "${BUILD_CACHE}/check_output.txt"; then
    echo "  [OK] disk-health --check --no-alerts (exit code: ${CHECK_EXIT})"
else
    echo "  [FAIL] disk-health --check failed or crashed with exit code ${CHECK_EXIT}"
    cat "${BUILD_CACHE}/check_output.txt"
    exit 1
fi

set +e
"${ROOT_DIR}/disk-health" --watch-mounts --no-alerts > "${BUILD_CACHE}/watch_output.txt"
WATCH_EXIT=$?
set -e
if [[ ${WATCH_EXIT} -le 2 ]] && grep -q "DISK HEALTH MONITOR" "${BUILD_CACHE}/watch_output.txt"; then
    echo "  [OK] disk-health --watch-mounts --no-alerts (exit code: ${WATCH_EXIT})"
else
    echo "  [FAIL] disk-health --watch-mounts failed or crashed with exit code ${WATCH_EXIT}"
    cat "${BUILD_CACHE}/watch_output.txt"
    exit 1
fi

set +e
"${ROOT_DIR}/disk-health" --deep > "${BUILD_CACHE}/deep_output.txt"
DEEP_EXIT=$?
set -e
if [[ ${DEEP_EXIT} -le 2 ]] && grep -q "DISK HEALTH MONITOR" "${BUILD_CACHE}/deep_output.txt"; then
    echo "  [OK] disk-health --deep (exit code: ${DEEP_EXIT})"
else
    echo "  [FAIL] disk-health --deep failed or crashed with exit code ${DEEP_EXIT}"
    cat "${BUILD_CACHE}/deep_output.txt"
    exit 1
fi

# Verify SingleInstanceLock O_NOFOLLOW symlink rejection in live binary (IMPROVE-V8-02)
SYMLINK_TARGET="${TEST_SANDBOX_DIR}/symlink_target.txt"
SYMLINK_LOCK="${DISK_HEALTH_CONFIG_DIR}/menubar.lock"
echo "CRITICAL_SYSTEM_DATA" > "${SYMLINK_TARGET}"
ln -sf "${SYMLINK_TARGET}" "${SYMLINK_LOCK}"
DISK_HEALTH_NO_DETACH=1 "${ROOT_DIR}/disk-health" --menubar > /dev/null 2>&1 || true
if [[ "$(cat "${SYMLINK_TARGET}")" == "CRITICAL_SYSTEM_DATA" ]]; then
    echo "  [OK] SingleInstanceLock O_NOFOLLOW symlink protection verified"
else
    echo "  [FAIL] SingleInstanceLock compromised symlink target!"
    exit 1
fi
rm -f "${SYMLINK_LOCK}" "${SYMLINK_TARGET}"

# Verify POSIX_SPAWN_SETSID Terminal detachment: parent must exit 0 immediately without blocking
DETACH_LOCK="${DISK_HEALTH_CONFIG_DIR}/menubar.lock"
/usr/bin/python3 -c '
import fcntl, os, subprocess, sys, time
lock_path = sys.argv[1]
bin_path = sys.argv[2]
fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
env = dict(os.environ)
env["TERM_PROGRAM"] = "Apple_Terminal"
env["DISK_HEALTH_FORCE_DETACH_TEST"] = "1"
t0 = time.time()
res = subprocess.run([bin_path, "--menubar"], env=env, timeout=3.0)
dt = time.time() - t0
assert res.returncode == 0, f"Expected returncode 0, got {res.returncode}"
assert dt < 2.0, f"Parent did not detach immediately (took {dt:.2f}s)"
time.sleep(0.4)
fcntl.flock(fd, fcntl.LOCK_UN)
os.close(fd)
' "${DETACH_LOCK}" "${ROOT_DIR}/disk-health"
rm -f "${DETACH_LOCK}"
echo "  [OK] POSIX_SPAWN_SETSID Terminal detachment verified (parent exits 0 immediately)"

# 4. Test Export & Import Configuration & Diagnostics (including --redact)
echo "--- [4/5] Testing Config & Diagnostic Exporters ---"
TEST_IMPORT_PATH="${TEST_SANDBOX_DIR}/config/import_test.json"
echo '{"pollIntervalSeconds": 22.0, "tempWarningCelsius": 48}' > "${TEST_IMPORT_PATH}"
"${ROOT_DIR}/disk-health" --import-config "${TEST_IMPORT_PATH}" > "${BUILD_CACHE}/import_cli_output.txt"
if grep -q "Configuration imported successfully" "${BUILD_CACHE}/import_cli_output.txt"; then
    echo "  [OK] disk-health --import-config"
else
    echo "  [FAIL] disk-health --import-config failed"
    cat "${BUILD_CACHE}/import_cli_output.txt"
    exit 1
fi
TEST_SECRET_TOKEN="test_secret_bot_token_8899"
CONFIG_EXPORT="$(TELEGRAM_BOT_TOKEN="${TEST_SECRET_TOKEN}" "${ROOT_DIR}/disk-health" --export-config)"
if echo "${CONFIG_EXPORT}" | grep -q "Protected" && ! echo "${CONFIG_EXPORT}" | grep -q "${TEST_SECRET_TOKEN}"; then
    echo "  [OK] disk-health --export-config masks secrets"
else
    echo "  [FAIL] disk-health --export-config did not mask secrets properly"
    exit 1
fi

UNMASKED_EXPORT="$(TELEGRAM_BOT_TOKEN="${TEST_SECRET_TOKEN}" "${ROOT_DIR}/disk-health" --export-config --unmasked)"
if echo "${UNMASKED_EXPORT}" | grep -q "${TEST_SECRET_TOKEN}"; then
    echo "  [OK] disk-health --export-config --unmasked unmasks secrets"
else
    echo "  [FAIL] disk-health --export-config --unmasked failed to output secret"
    exit 1
fi

CLEAN_EXPORT="$(TELEGRAM_BOT_TOKEN="" "${ROOT_DIR}/disk-health" --export-config)"
if echo "${CLEAN_EXPORT}" | grep -q "alertCooldownSeconds"; then
    echo "  [OK] disk-health --export-config outputs valid configuration structure"
else
    echo "  [FAIL] disk-health --export-config failed on clean configuration"
    exit 1
fi

TEST_DIAG_PATH="${TEST_SANDBOX_DIR}/logs/test_diag_export.json"
"${ROOT_DIR}/disk-health" --export-diagnostics "${TEST_DIAG_PATH}" --redact > /dev/null
if [[ -f "${TEST_DIAG_PATH}" ]] && grep -q "reportVersion" "${TEST_DIAG_PATH}" && grep -q "REDACTED_HOST" "${TEST_DIAG_PATH}"; then
    echo "  [OK] disk-health --export-diagnostics --redact generated valid redacted JSON report"
    rm -f "${TEST_DIAG_PATH}"
else
    echo "  [FAIL] disk-health --export-diagnostics --redact failed"
    exit 1
fi

TEST_HTML_PATH="${TEST_SANDBOX_DIR}/logs/test_diag_export.html"
"${ROOT_DIR}/disk-health" --export-html "${TEST_HTML_PATH}" --redact > /dev/null
if [[ -f "${TEST_HTML_PATH}" ]] && grep -q "<!DOCTYPE html>" "${TEST_HTML_PATH}" && grep -q "REDACTED" "${TEST_HTML_PATH}"; then
    echo "  [OK] disk-health --export-html --redact generated valid redacted HTML report"
    rm -f "${TEST_HTML_PATH}"
else
    echo "  [FAIL] disk-health --export-html --redact failed"
    exit 1
fi

set +e
"${ROOT_DIR}/disk-health" --device disk99999999 --surface-scan quick > "${BUILD_CACHE}/missing_device.txt"
MISSING_EXIT=$?
"${ROOT_DIR}/disk-health" --device disk99999999 --verify > "${BUILD_CACHE}/missing_verify.txt"
MISSING_VERIFY_EXIT=$?
set -e
if [[ ${MISSING_EXIT} -ne 2 ]] || ! grep -q "disk99999999" "${BUILD_CACHE}/missing_device.txt"; then
    echo "  [FAIL] Missing device must abort the scan without falling back to another volume"
    exit 1
fi
if [[ ${MISSING_VERIFY_EXIT} -ne 2 ]] || ! grep -q "disk99999999" "${BUILD_CACHE}/missing_verify.txt"; then
    echo "  [FAIL] Missing device must abort --verify with exit 2 without falling back to another volume (got exit ${MISSING_VERIFY_EXIT})"
    cat "${BUILD_CACHE}/missing_verify.txt"
    exit 1
fi
echo "  [OK] Missing device aborts both --surface-scan and --verify with exit 2"

set +e
"${ROOT_DIR}/disk-health" --surface-scan quick > "${BUILD_CACHE}/surface_scan_output.txt"
SURFACE_EXIT=$?
set -e
if [[ ${SURFACE_EXIT} -le 2 ]] && grep -q "Surface Read Validation" "${BUILD_CACHE}/surface_scan_output.txt" && grep -q "Scan Coverage:" "${BUILD_CACHE}/surface_scan_output.txt"; then
    echo "  [OK] disk-health --surface-scan quick executed successfully (exit code: ${SURFACE_EXIT})"
else
    echo "  [FAIL] disk-health --surface-scan quick failed or crashed with exit code ${SURFACE_EXIT}"
    cat "${BUILD_CACHE}/surface_scan_output.txt"
    exit 1
fi

set +e
"${ROOT_DIR}/disk-health" --surface-scan=standard > "${BUILD_CACHE}/surface_scan_standard_output.txt"
SURFACE_STD_EXIT=$?
set -e
if [[ ${SURFACE_STD_EXIT} -le 2 ]] && grep -q "Surface Read Validation" "${BUILD_CACHE}/surface_scan_standard_output.txt" && grep -q "Scan Coverage:" "${BUILD_CACHE}/surface_scan_standard_output.txt"; then
    echo "  [OK] disk-health --surface-scan=standard executed successfully (exit code: ${SURFACE_STD_EXIT})"
else
    echo "  [FAIL] disk-health --surface-scan=standard failed or crashed with exit code ${SURFACE_STD_EXIT}"
    cat "${BUILD_CACHE}/surface_scan_standard_output.txt"
    exit 1
fi

TEST_HOOK_SCRIPT="${TEST_SANDBOX_DIR}/test_hook.sh"
TEST_HOOK_LOG="${TEST_SANDBOX_DIR}/test_hook_out.txt"
cat << EOF > "${TEST_HOOK_SCRIPT}"
#!/bin/sh
echo "HOOK_OK event=\${DISK_HEALTH_EVENT} device=\${DISK_HEALTH_DEVICE}" > "${TEST_HOOK_LOG}"
EOF
chmod 700 "${TEST_HOOK_SCRIPT}"
HOOK_OUT="$(ALERT_SCRIPT_PATH="${TEST_HOOK_SCRIPT}" "${ROOT_DIR}/disk-health" --test-alert-script 2>&1)"
if echo "${HOOK_OUT}" | grep -q "Alert script executed successfully" && grep -q "HOOK_OK" "${TEST_HOOK_LOG}"; then
    echo "  [OK] disk-health --test-alert-script executed hook successfully"
    rm -f "${TEST_HOOK_SCRIPT}" "${TEST_HOOK_LOG}"
else
    echo "  [FAIL] disk-health --test-alert-script failed"
    echo "${HOOK_OUT}"
    exit 1
fi

# 5. Verify Project Assets, Code Signing, Version Sync & 0600 Runtime Permissions
echo "--- [5/5] Verifying Bundle Signing, Version Sync, 0600 Permissions & Assets ---"
if [[ -d "${ROOT_DIR}/logs" ]]; then
    echo "  [OK] logs/ directory exists"
else
    echo "  [FAIL] logs/ directory missing"
    exit 1
fi

if [[ ! -d "${ROOT_DIR}/config" ]]; then
    echo "  [OK] obsolete root config/ directory does not exist"
else
    echo "  [FAIL] obsolete root config/ directory still exists"
    exit 1
fi

if [[ -f "${ROOT_DIR}/assets/AppIcon.icns" ]] && [[ -f "${ROOT_DIR}/assets/AppIcon.png" ]]; then
    echo "  [OK] AppIcon assets exist in assets/"
else
    echo "  [FAIL] AppIcon assets missing in assets/"
    exit 1
fi

if [[ -f "${ROOT_DIR}/DiskHealthMonitor.app/Contents/Resources/AppIcon.icns" ]]; then
    echo "  [OK] AppIcon.icns bundled in app Resources"
else
    echo "  [FAIL] AppIcon.icns not bundled in DiskHealthMonitor.app"
    exit 1
fi

ICON_PLIST=$(plutil -extract CFBundleIconFile raw "${ROOT_DIR}/DiskHealthMonitor.app/Contents/Info.plist" 2>/dev/null || echo "")
if [[ "${ICON_PLIST}" == "AppIcon" ]]; then
    echo "  [OK] Info.plist CFBundleIconFile is set to AppIcon"
else
    echo "  [FAIL] Info.plist CFBundleIconFile is not set to AppIcon: '${ICON_PLIST}'"
    exit 1
fi

SRC_VER="$(sed -n 's/^public let kAppVersion = "\([^"]*\)"/\1/p' "${ROOT_DIR}/src/models/HealthModels.swift" | head -n 1)"
SRC_BLD="$(sed -n 's/^public let kAppBuildNumber = "\([^"]*\)"/\1/p' "${ROOT_DIR}/src/models/HealthModels.swift" | head -n 1)"
PLIST_VER="$(plutil -extract CFBundleShortVersionString raw "${ROOT_DIR}/DiskHealthMonitor.app/Contents/Info.plist" 2>/dev/null || echo "")"
PLIST_BLD="$(plutil -extract CFBundleVersion raw "${ROOT_DIR}/DiskHealthMonitor.app/Contents/Info.plist" 2>/dev/null || echo "")"
if [[ "${SRC_VER}" == "${PLIST_VER}" ]] && [[ "${SRC_BLD}" == "${PLIST_BLD}" ]]; then
    echo "  [OK] Info.plist version (${PLIST_VER} Build ${PLIST_BLD}) synchronized with HealthModels.swift"
else
    echo "  [FAIL] Version drift: HealthModels=${SRC_VER}/${SRC_BLD} vs Info.plist=${PLIST_VER}/${PLIST_BLD}"
    exit 1
fi

codesign --verify --deep --strict "${ROOT_DIR}/DiskHealthMonitor.app"
echo "  [OK] codesign --verify --deep --strict passed on DiskHealthMonitor.app"

for runtime_file in "${DISK_HEALTH_CONFIG_DIR}/config.json" "${DISK_HEALTH_CONFIG_DIR}/state.json" "${DISK_HEALTH_CONFIG_DIR}/history.json"; do
    if [[ -f "${runtime_file}" ]]; then
        PERM="$(stat -f '%Lp' "${runtime_file}")"
        if [[ "${PERM}" == "600" ]]; then
            echo "  [OK] $(basename "${runtime_file}") has strict 0600 permissions"
        else
            echo "  [FAIL] $(basename "${runtime_file}") has unexpected permissions: ${PERM} (expected 600)"
            exit 1
        fi
    fi
done

rm -rf "${TEST_SANDBOX_DIR}"

echo "================================================================================"
echo "🎉 ALL TESTS PASSED SUCCESSFULLY!"
echo "================================================================================"

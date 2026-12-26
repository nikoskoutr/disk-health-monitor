#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="DiskHealthMonitor"
BUNDLE_ID="${BUNDLE_ID:-io.github.disk-health-monitor}"
APP_BUNDLE="${SCRIPT_DIR}/${APP_NAME}.app"
BUILD_CACHE_DIR="${SCRIPT_DIR}/.build-cache"
LAUNCH_AGENTS_DIR="${HOME}/Library/LaunchAgents"
SERVICE_PLIST="${LAUNCH_AGENTS_DIR}/${BUNDLE_ID}.plist"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

# Single source of truth for version & build number from src/models/HealthModels.swift
APP_VERSION="$(sed -n 's/^public let kAppVersion = "\([^"]*\)"/\1/p' "${SCRIPT_DIR}/src/models/HealthModels.swift" | head -n 1)"
APP_BUILD="$(sed -n 's/^public let kAppBuildNumber = "\([^"]*\)"/\1/p' "${SCRIPT_DIR}/src/models/HealthModels.swift" | head -n 1)"
if [[ -z "${APP_VERSION}" ]] || [[ -z "${APP_BUILD}" ]]; then
    echo "❌ Failed to extract kAppVersion / kAppBuildNumber from src/models/HealthModels.swift" >&2
    exit 1
fi

# Parse all CLI flags cleanly (supports multi-flag combinations and rejects unknown options)
OPT_TEST=false
OPT_SANITIZE=false
OPT_UNINSTALL_SERVICE=false
OPT_UNIVERSAL=false
OPT_PACKAGE=false
OPT_REGENERATE_ICON=false
OPT_SYNC_APPS=false
OPT_INSTALL_APP=false
OPT_INSTALL_CLI=false
OPT_INSTALL_SERVICE=false

for arg in "$@"; do
    case "${arg}" in
        --test)              OPT_TEST=true ;;
        --sanitize)          OPT_SANITIZE=true ;;
        --uninstall-service) OPT_UNINSTALL_SERVICE=true ;;
        --universal)         OPT_UNIVERSAL=true ;;
        --package)           OPT_PACKAGE=true; OPT_UNIVERSAL=true ;;
        --regenerate-icon)   OPT_REGENERATE_ICON=true ;;
        --sync-apps)         OPT_SYNC_APPS=true ;;
        --install-app)       OPT_INSTALL_APP=true; OPT_SYNC_APPS=true ;;
        --install-cli)       OPT_INSTALL_CLI=true ;;
        --install-service|--service) OPT_INSTALL_SERVICE=true; OPT_SYNC_APPS=true ;;
        -h|--help)
            echo "Usage: $0 [--test [--sanitize] | --universal | --package | --regenerate-icon | --sync-apps | --install-app | --install-cli | --install-service | --uninstall-service]"
            exit 0
            ;;
        *)
            echo "❌ Unknown option: '${arg}'" >&2
            echo "Usage: $0 [--test [--sanitize] | --universal | --package | --regenerate-icon | --sync-apps | --install-app | --install-cli | --install-service | --uninstall-service]" >&2
            exit 64
            ;;
    esac
done

sign_artifact() {
    local target="$1"
    xattr -cr "${target}" 2>/dev/null || true
    if [[ "${SIGN_IDENTITY}" == "-" ]]; then
        codesign --force --deep --sign - "${target}"
    else
        codesign --force --deep --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${target}"
    fi
}

notarize_artifact() {
    local target="$1"
    if [[ -n "${NOTARY_PROFILE}" ]] && [[ "${SIGN_IDENTITY}" != "-" ]]; then
        echo "  -> Notarizing $(basename "${target}") via profile '${NOTARY_PROFILE}'..."
        xcrun notarytool submit "${target}" --keychain-profile "${NOTARY_PROFILE}" --wait
        if [[ "${target}" == *.dmg ]] || [[ "${target}" == *.app ]]; then
            xcrun stapler staple "${target}"
        fi
    fi
}

# Handle test suite command
if [[ "${OPT_TEST}" == "true" ]]; then
    if [[ "${OPT_SANITIZE}" == "true" ]]; then
        "${SCRIPT_DIR}/tests/run_tests.sh" --sanitize
    else
        "${SCRIPT_DIR}/tests/run_tests.sh"
    fi
    exit 0
fi

# Handle uninstall service command
if [[ "${OPT_UNINSTALL_SERVICE}" == "true" ]]; then
    echo "🛑 Unloading and removing LaunchAgent service..."
    launchctl bootout "gui/$(id -u)/${BUNDLE_ID}" 2>/dev/null || true
    rm -f "${SERVICE_PLIST}"
    echo "✅ Service uninstalled successfully."
    exit 0
fi

echo "🔨 Building ${APP_NAME}.app v${APP_VERSION} (Build ${APP_BUILD}) in ${SCRIPT_DIR}..."
mkdir -p "${BUILD_CACHE_DIR}" "${SCRIPT_DIR}/logs"

# Stage new .app bundle atomically inside .build-cache before replacing APP_BUNDLE
STAGE_BUNDLE="${BUILD_CACHE_DIR}/${APP_NAME}.app.stage.$$"
CONTENTS_DIR="${STAGE_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
STAGE_BINARY="${MACOS_DIR}/${APP_NAME}"
BINARY_PATH="${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

rm -rf "${STAGE_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
trap 'rm -rf "${STAGE_BUNDLE}"' EXIT

# Migrate any legacy config/ directory files to logs/
if [[ -d "${SCRIPT_DIR}/config" ]]; then
    for f in health.log latest_status.json state.json launchd.out.log launchd.err.log; do
        if [[ -f "${SCRIPT_DIR}/config/${f}" ]]; then
            mv -f "${SCRIPT_DIR}/config/${f}" "${SCRIPT_DIR}/logs/${f}"
        fi
    done
    rmdir "${SCRIPT_DIR}/config" 2>/dev/null || true
fi

export TMPDIR="${BUILD_CACHE_DIR}"

# 1. Compile C11 IOKit/NVMe SMART Bridge with hardened flags
HOST_ARCH="$(uname -m)"
ARCH_FLAGS=(-mmacosx-version-min=13.0)
if [[ "${OPT_UNIVERSAL}" == "true" ]]; then
    echo "🌐 Building Universal Binary (arm64 + x86_64)..."
    ARCH_FLAGS+=(-arch arm64 -arch x86_64)
fi
C_HARDEN_FLAGS=(-std=c11 -O2 -ffunction-sections -fdata-sections -Wall -Wextra -Werror=implicit-function-declaration -Wshadow -fstack-protector-strong)

BRIDGE_OBJECTS=()
while IFS= read -r -d '' c_file; do
    obj_path="${BUILD_CACHE_DIR}/$(basename "${c_file%.c}").o"
    clang "${C_HARDEN_FLAGS[@]}" "${ARCH_FLAGS[@]}" -c "${c_file}" -o "${obj_path}"
    BRIDGE_OBJECTS+=("${obj_path}")
done < <(find "${SCRIPT_DIR}/src/bridge" -maxdepth 1 -name "*.c" -print0 | sort -z)

# 2. Compile App Icon if needed
if [[ ! -f "${SCRIPT_DIR}/assets/AppIcon.icns" ]] || [[ "${OPT_REGENERATE_ICON}" == "true" ]]; then
    echo "🎨 Generating App Icon assets..."
    mkdir -p "${SCRIPT_DIR}/assets"
    swiftc -O \
        -module-cache-path "${BUILD_CACHE_DIR}/ModuleCache" \
        "${SCRIPT_DIR}/scripts/generate_app_icon.swift" \
        -framework AppKit \
        -o "${BUILD_CACHE_DIR}/generate_app_icon"
    "${BUILD_CACHE_DIR}/generate_app_icon" "${SCRIPT_DIR}/assets/AppIcon.png"

    ICONSET="${BUILD_CACHE_DIR}/AppIcon.iconset"
    mkdir -p "${ICONSET}"
    sips -z 16 16     "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_16x16.png" > /dev/null
    sips -z 32 32     "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_16x16@2x.png" > /dev/null
    sips -z 32 32     "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_32x32.png" > /dev/null
    sips -z 64 64     "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_32x32@2x.png" > /dev/null
    sips -z 128 128   "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_128x128.png" > /dev/null
    sips -z 256 256   "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_128x128@2x.png" > /dev/null
    sips -z 256 256   "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_256x256.png" > /dev/null
    sips -z 512 512   "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_256x256@2x.png" > /dev/null
    sips -z 512 512   "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_512x512.png" > /dev/null
    sips -z 1024 1024 "${SCRIPT_DIR}/assets/AppIcon.png" --out "${ICONSET}/icon_512x512@2x.png" > /dev/null
    iconutil -c icns "${ICONSET}" -o "${SCRIPT_DIR}/assets/AppIcon.icns"
    rm -rf "${ICONSET}" "${BUILD_CACHE_DIR}/generate_app_icon"
fi

if [[ -f "${SCRIPT_DIR}/assets/AppIcon.icns" ]]; then
    cp "${SCRIPT_DIR}/assets/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# 3. Gather all Swift source files from src/
SWIFT_SOURCES=()
while IFS= read -r -d '' file; do
    SWIFT_SOURCES+=("$file")
done < <(find "${SCRIPT_DIR}/src" -name "*.swift" -print0 | sort -z)

SWIFT_FRAMEWORKS=(
    -framework Cocoa
    -framework SwiftUI
    -framework IOKit
    -framework CoreFoundation
    -framework UserNotifications
    -framework Security
    -framework LocalAuthentication
    -framework DiskArbitration
    -framework Network
)

# 4. Compile Swift App + Link with C Bridge and macOS Frameworks
if [[ "${OPT_UNIVERSAL}" == "true" ]]; then
    swiftc -O -whole-module-optimization -strict-concurrency=targeted -Xlinker -dead_strip \
        -target arm64-apple-macos13.0 \
        -module-cache-path "${BUILD_CACHE_DIR}/ModuleCache-arm64" \
        -import-objc-header "${SCRIPT_DIR}/src/bridge/DiskHealthBridge.h" \
        "${SWIFT_SOURCES[@]}" \
        "${BRIDGE_OBJECTS[@]}" \
        "${SWIFT_FRAMEWORKS[@]}" \
        -o "${BUILD_CACHE_DIR}/${APP_NAME}-arm64"

    swiftc -O -whole-module-optimization -strict-concurrency=targeted -Xlinker -dead_strip \
        -target x86_64-apple-macos13.0 \
        -module-cache-path "${BUILD_CACHE_DIR}/ModuleCache-x86_64" \
        -import-objc-header "${SCRIPT_DIR}/src/bridge/DiskHealthBridge.h" \
        "${SWIFT_SOURCES[@]}" \
        "${BRIDGE_OBJECTS[@]}" \
        "${SWIFT_FRAMEWORKS[@]}" \
        -o "${BUILD_CACHE_DIR}/${APP_NAME}-x86_64"

    lipo -create -output "${STAGE_BINARY}" "${BUILD_CACHE_DIR}/${APP_NAME}-arm64" "${BUILD_CACHE_DIR}/${APP_NAME}-x86_64"
    if [[ "${OPT_PACKAGE}" != "true" ]]; then
        rm -f "${BUILD_CACHE_DIR}/${APP_NAME}-arm64" "${BUILD_CACHE_DIR}/${APP_NAME}-x86_64"
    fi
else
    swiftc -O -whole-module-optimization -strict-concurrency=targeted -Xlinker -dead_strip \
        -target "${HOST_ARCH}-apple-macos13.0" \
        -module-cache-path "${BUILD_CACHE_DIR}/ModuleCache" \
        -import-objc-header "${SCRIPT_DIR}/src/bridge/DiskHealthBridge.h" \
        "${SWIFT_SOURCES[@]}" \
        "${BRIDGE_OBJECTS[@]}" \
        "${SWIFT_FRAMEWORKS[@]}" \
        -o "${STAGE_BINARY}"
fi

rm -f "${BRIDGE_OBJECTS[@]}"
chmod +x "${STAGE_BINARY}"

# 5. Generate Info.plist synchronized with HealthModels.swift
cat << EOF > "${CONTENTS_DIR}/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>Disk Health Monitor</string>
    <key>CFBundleDisplayName</key>
    <string>macOS Disk Health Monitor</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Disk Health Monitor sends optional storage health webhook notifications to local network endpoints configured by the user.</string>
</dict>
</plist>
EOF

printf "APPL????" > "${CONTENTS_DIR}/PkgInfo"

# Sign staged bundle, then swap atomically into APP_BUNDLE
sign_artifact "${STAGE_BUNDLE}"
rm -rf "${APP_BUNDLE}"
mv -f "${STAGE_BUNDLE}" "${APP_BUNDLE}"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${APP_BUNDLE}" 2>/dev/null || true

# Optional /Applications or ~/Applications sync / fresh install
DO_APP_SYNC="${OPT_SYNC_APPS}"
APP_SYNCED_ANY=false
SYNCED_APP_PATH=""

for DEST_APP_DIR in "/Applications" "${HOME}/Applications"; do
    if [[ -d "${DEST_APP_DIR}/${APP_NAME}.app" ]] && [[ -w "${DEST_APP_DIR}" ]]; then
        if [[ -n "${CI:-}" ]]; then
            echo "ℹ️  CI environment detected; skipping ${DEST_APP_DIR}/${APP_NAME}.app sync."
            continue
        fi

        SHOULD_SYNC="${DO_APP_SYNC}"
        if [[ "${SHOULD_SYNC}" == "false" ]]; then
            if [ -t 0 ]; then
                read -r -p "🔄 Existing ${APP_NAME}.app found in ${DEST_APP_DIR}. Sync updated build? [y/N] " SYNC_REPLY < /dev/tty || true
                if [[ "${SYNC_REPLY:-}" =~ ^[Yy]$ ]]; then
                    SHOULD_SYNC=true
                fi
            else
                echo "ℹ️  Existing ${APP_NAME}.app found in ${DEST_APP_DIR}. Pass --sync-apps to update it."
            fi
        fi

        if [[ "${SHOULD_SYNC}" == "true" ]]; then
            STAGE_APP="${DEST_APP_DIR}/.${APP_NAME}.app.tmp.$$"
            rm -rf "${STAGE_APP}"
            ditto "${APP_BUNDLE}" "${STAGE_APP}"
            sign_artifact "${STAGE_APP}"

            rm -rf "${DEST_APP_DIR}/${APP_NAME}.app"
            mv -f "${STAGE_APP}" "${DEST_APP_DIR}/${APP_NAME}.app"
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${DEST_APP_DIR}/${APP_NAME}.app" 2>/dev/null || true
            echo "🔄 Synced updated ${APP_NAME}.app to ${DEST_APP_DIR}/${APP_NAME}.app"
            APP_SYNCED_ANY=true
            if [[ -z "${SYNCED_APP_PATH}" ]]; then
                SYNCED_APP_PATH="${DEST_APP_DIR}/${APP_NAME}.app"
            fi
        fi
    fi
done

if [[ "${OPT_INSTALL_APP}" == "true" ]] && [[ "${APP_SYNCED_ANY}" == "false" ]] && [[ -z "${CI:-}" ]]; then
    FRESH_DEST=""
    if [[ -d "/Applications" ]] && [[ -w "/Applications" ]]; then
        FRESH_DEST="/Applications"
    else
        mkdir -p "${HOME}/Applications"
        FRESH_DEST="${HOME}/Applications"
    fi
    STAGE_APP="${FRESH_DEST}/.${APP_NAME}.app.tmp.$$"
    rm -rf "${STAGE_APP}"
    ditto "${APP_BUNDLE}" "${STAGE_APP}"
    sign_artifact "${STAGE_APP}"
    mv -f "${STAGE_APP}" "${FRESH_DEST}/${APP_NAME}.app"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "${FRESH_DEST}/${APP_NAME}.app" 2>/dev/null || true
    echo "✅ Installed ${APP_NAME}.app to ${FRESH_DEST}/${APP_NAME}.app"
    SYNCED_APP_PATH="${FRESH_DEST}/${APP_NAME}.app"
fi

# 6. Create local CLI wrapper symlink (build output, ignored by git)
ln -sf "${APP_NAME}.app/Contents/MacOS/${APP_NAME}" "${SCRIPT_DIR}/disk-health"

# Optional: Install CLI globally if requested
if [[ "${OPT_INSTALL_CLI}" == "true" ]]; then
    INSTALL_DIR=""
    if [ -d "/usr/local/bin" ] && [ -w "/usr/local/bin" ]; then
        INSTALL_DIR="/usr/local/bin"
    elif [ -d "${HOME}/.local/bin" ]; then
        INSTALL_DIR="${HOME}/.local/bin"
    fi

    if [ -n "${INSTALL_DIR}" ]; then
        CLI_TARGET="${SYNCED_APP_PATH:+${SYNCED_APP_PATH}/Contents/MacOS/${APP_NAME}}"
        CLI_TARGET="${CLI_TARGET:-${BINARY_PATH}}"
        ln -sf "${CLI_TARGET}" "${INSTALL_DIR}/disk-health"
        echo "✅ Installed CLI to ${INSTALL_DIR}/disk-health -> ${CLI_TARGET}"
    else
        echo "⚠️  Could not find writable /usr/local/bin or ~/.local/bin to install CLI."
    fi
fi

echo "✅ Built ${APP_BUNDLE} (v${APP_VERSION} Build ${APP_BUILD})"
echo "   CLI symlink: ${SCRIPT_DIR}/disk-health"

# 7. Service Installation (prefers synced /Applications binary path when available)
if [[ "${OPT_INSTALL_SERVICE}" == "true" ]]; then
    echo "📦 Installing LaunchAgent into ${LAUNCH_AGENTS_DIR}..."
    CONFIG_LOG_DIR="${HOME}/.config/disk-health-monitor/logs"
    mkdir -p "${LAUNCH_AGENTS_DIR}"
    mkdir -p "${CONFIG_LOG_DIR}"
    mkdir -p "${SCRIPT_DIR}/logs"

    SERVICE_BINARY="${SYNCED_APP_PATH:+${SYNCED_APP_PATH}/Contents/MacOS/${APP_NAME}}"
    SERVICE_BINARY="${SERVICE_BINARY:-${BINARY_PATH}}"

    cat << EOF > "${SERVICE_PLIST}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${BUNDLE_ID}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${SERVICE_BINARY}</string>
        <string>--menubar</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${CONFIG_LOG_DIR}</string>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>StandardOutPath</key>
    <string>${CONFIG_LOG_DIR}/launchd.out.log</string>
    <key>StandardErrorPath</key>
    <string>${CONFIG_LOG_DIR}/launchd.err.log</string>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF
    chmod 600 "${SERVICE_PLIST}"

    launchctl bootout "gui/$(id -u)/${BUNDLE_ID}" 2>/dev/null || true
    LOCK_FILE="${HOME}/.config/disk-health-monitor/menubar.lock"
    if [[ -f "${LOCK_FILE}" ]]; then
        RUNNING_PID="$(tr -cd '0-9' < "${LOCK_FILE}")"
        if [[ -n "${RUNNING_PID}" ]] && kill -0 "${RUNNING_PID}" 2>/dev/null; then
            PROC_COMM="$(ps -p "${RUNNING_PID}" -o comm= 2>/dev/null || true)"
            if [[ "${PROC_COMM}" == *DiskHealthMonitor* ]]; then
                kill "${RUNNING_PID}" 2>/dev/null || true
                for _ in {1..20}; do
                    kill -0 "${RUNNING_PID}" 2>/dev/null || break
                    sleep 0.1
                done
            fi
        fi
    fi
    launchctl bootstrap "gui/$(id -u)" "${SERVICE_PLIST}"
    echo "🚀 LaunchAgent registered: ${SERVICE_PLIST} -> ${SERVICE_BINARY}"
fi

# 8. Release Packaging (--package)
if [[ "${OPT_PACKAGE}" == "true" ]]; then
    DIST_DIR="${SCRIPT_DIR}/dist"
    rm -rf "${DIST_DIR}"
    mkdir -p "${DIST_DIR}"

    echo "📦 Packaging Architecture-Specific & Universal Release Assets into ${DIST_DIR}..."

    create_arch_dmg() {
        local SOURCE_APP="$1"
        local OUTPUT_DMG="$2"
        local VOL_LABEL="$3"
        local STAGE_DIR="${BUILD_CACHE_DIR}/dmg-stage-$$"
        local TMP_RAW="${BUILD_CACHE_DIR}/raw-$$.dmg"
        trap 'rm -rf "${STAGE_DIR}" "${TMP_RAW}"' RETURN

        rm -rf "${STAGE_DIR}" "${TMP_RAW}"
        mkdir -p "${STAGE_DIR}"
        cp -R "${SOURCE_APP}" "${STAGE_DIR}/${APP_NAME}.app"
        ln -s /Applications "${STAGE_DIR}/Applications"
        cp "${SCRIPT_DIR}/README.md" "${SCRIPT_DIR}/LICENSE" "${STAGE_DIR}/"

        if ! hdiutil create -volname "${VOL_LABEL}" \
                -srcfolder "${STAGE_DIR}" \
                -ov -format UDZO \
                "${OUTPUT_DMG}" > /dev/null; then
            hdiutil makehybrid -hfs -hfs-volume-name "${VOL_LABEL}" -o "${TMP_RAW}" "${STAGE_DIR}" > /dev/null
            hdiutil convert "${TMP_RAW}" -format UDZO -o "${OUTPUT_DMG}" -ov > /dev/null
        fi

        if [[ ! -s "${OUTPUT_DMG}" ]]; then
            echo "❌ Error: Failed to produce valid DMG at ${OUTPUT_DMG}" >&2
            exit 1
        fi
        notarize_artifact "${OUTPUT_DMG}"
    }

    # 1. Standalone Architecture-Specific CLI Binaries (signed)
    echo "  -> Exporting & signing standalone CLI binaries (arm64, x86_64, universal)..."
    cp "${BUILD_CACHE_DIR}/${APP_NAME}-arm64" "${DIST_DIR}/disk-health-arm64"
    chmod +x "${DIST_DIR}/disk-health-arm64"
    sign_artifact "${DIST_DIR}/disk-health-arm64"

    cp "${BUILD_CACHE_DIR}/${APP_NAME}-x86_64" "${DIST_DIR}/disk-health-x86_64"
    chmod +x "${DIST_DIR}/disk-health-x86_64"
    sign_artifact "${DIST_DIR}/disk-health-x86_64"

    cp "${BINARY_PATH}" "${DIST_DIR}/disk-health-universal"
    chmod +x "${DIST_DIR}/disk-health-universal"
    sign_artifact "${DIST_DIR}/disk-health-universal"

    # 2. Architecture-Specific Application Bundles
    ARM_APP="${BUILD_CACHE_DIR}/${APP_NAME}-arm64.app"
    X86_APP="${BUILD_CACHE_DIR}/${APP_NAME}-x86_64.app"
    rm -rf "${ARM_APP}" "${X86_APP}"
    cp -R "${APP_BUNDLE}" "${ARM_APP}"
    cp -R "${APP_BUNDLE}" "${X86_APP}"
    cp "${BUILD_CACHE_DIR}/${APP_NAME}-arm64" "${ARM_APP}/Contents/MacOS/${APP_NAME}"
    cp "${BUILD_CACHE_DIR}/${APP_NAME}-x86_64" "${X86_APP}/Contents/MacOS/${APP_NAME}"
    sign_artifact "${ARM_APP}"
    sign_artifact "${X86_APP}"

    # 3. Zip Archives
    echo "  -> Packaging arm64 (Apple Silicon) ZIP..."
    ditto -c -k --sequesterRsrc --keepParent "${ARM_APP}" "${DIST_DIR}/${APP_NAME}-macOS-arm64.zip"
    notarize_artifact "${DIST_DIR}/${APP_NAME}-macOS-arm64.zip"

    echo "  -> Packaging x86_64 (Intel) ZIP..."
    ditto -c -k --sequesterRsrc --keepParent "${X86_APP}" "${DIST_DIR}/${APP_NAME}-macOS-x86_64.zip"
    notarize_artifact "${DIST_DIR}/${APP_NAME}-macOS-x86_64.zip"

    echo "  -> Packaging Universal (arm64 + x86_64) ZIP..."
    ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${DIST_DIR}/${APP_NAME}-macOS-universal.zip"
    notarize_artifact "${DIST_DIR}/${APP_NAME}-macOS-universal.zip"
    cp "${DIST_DIR}/${APP_NAME}-macOS-universal.zip" "${DIST_DIR}/${APP_NAME}-macOS.zip"

    # 4. DMGs
    echo "  -> Packaging arm64 (Apple Silicon) DMG..."
    create_arch_dmg "${ARM_APP}" "${DIST_DIR}/${APP_NAME}-macOS-arm64.dmg" "Disk Health Monitor (arm64)"

    echo "  -> Packaging x86_64 (Intel) DMG..."
    create_arch_dmg "${X86_APP}" "${DIST_DIR}/${APP_NAME}-macOS-x86_64.dmg" "Disk Health Monitor (x86_64)"

    echo "  -> Packaging Universal (arm64 + x86_64) DMG..."
    create_arch_dmg "${APP_BUNDLE}" "${DIST_DIR}/${APP_NAME}-macOS-universal.dmg" "Disk Health Monitor (Universal)"
    cp "${DIST_DIR}/${APP_NAME}-macOS-universal.dmg" "${DIST_DIR}/${APP_NAME}.dmg"

    # Clean temporary stage bundles
    rm -rf "${ARM_APP}" "${X86_APP}" "${BUILD_CACHE_DIR}/${APP_NAME}-arm64" "${BUILD_CACHE_DIR}/${APP_NAME}-x86_64"

    # 5. Generate Checksums
    (
        cd "${DIST_DIR}"
        shasum -a 256 \
            "${APP_NAME}-macOS-arm64.dmg" \
            "${APP_NAME}-macOS-arm64.zip" \
            "disk-health-arm64" \
            "${APP_NAME}-macOS-x86_64.dmg" \
            "${APP_NAME}-macOS-x86_64.zip" \
            "disk-health-x86_64" \
            "${APP_NAME}-macOS-universal.dmg" \
            "${APP_NAME}-macOS-universal.zip" \
            "disk-health-universal" \
            "${APP_NAME}.dmg" \
            "${APP_NAME}-macOS.zip" > SHA256SUMS.txt
    )

    echo "✅ Release assets packaged in ${DIST_DIR}:"
    ls -lh "${DIST_DIR}"
fi

#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_PKG_DIR="${ROOT_DIR}/App"
BUILD_DIR="${ROOT_DIR}/build"
APP_BUNDLE="${BUILD_DIR}/Shot Review.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

CONFIG="debug"
if [[ "${1:-}" == "--release" ]]; then
    CONFIG="release"
elif [[ -n "${1:-}" ]]; then
    echo "Usage: $0 [--release]" >&2
    exit 2
fi

export TMPDIR="${TMPDIR:-/tmp}"
if [[ ! -w "${TMPDIR}" ]]; then
    export TMPDIR="/tmp"
fi
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/shotreview-clang-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/shotreview-swift-cache}"
mkdir -p "${CLANG_MODULE_CACHE_PATH}" "${SWIFTPM_MODULECACHE_OVERRIDE}"

echo "==> Building ShotReview and shotreview-mcp (${CONFIG})..."
swift build \
    --package-path "${APP_PKG_DIR}" \
    --configuration "${CONFIG}" \
    --disable-sandbox \
    --product ShotReview
swift build \
    --package-path "${APP_PKG_DIR}" \
    --configuration "${CONFIG}" \
    --disable-sandbox \
    --product shotreview-mcp

BIN_DIR="$(swift build --package-path "${APP_PKG_DIR}" --configuration "${CONFIG}" --disable-sandbox --show-bin-path)"
SHOTREVIEW_BIN="${BIN_DIR}/ShotReview"
MCP_BIN="${BIN_DIR}/shotreview-mcp"
ICON_PATH="${ROOT_DIR}/Branding/AppIcon.icns"

for required in "${SHOTREVIEW_BIN}" "${MCP_BIN}" "${ICON_PATH}"; do
    if [[ ! -f "${required}" ]]; then
        echo "error: missing required build input: ${required}" >&2
        exit 1
    fi
done

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}" "${RESOURCES_DIR}/Scripts"

cp "${SHOTREVIEW_BIN}" "${MACOS_DIR}/ShotReview"
cp "${MCP_BIN}" "${MACOS_DIR}/shotreview-mcp"
chmod +x "${MACOS_DIR}/ShotReview" "${MACOS_DIR}/shotreview-mcp"
cp "${ICON_PATH}" "${RESOURCES_DIR}/AppIcon.icns"

# Bundle Python helper scripts (detect_shots.py, render scripts, etc.)
if [[ -f "${ROOT_DIR}/Tools/detect_shots.py" ]]; then
    cp "${ROOT_DIR}/Tools/detect_shots.py" "${RESOURCES_DIR}/Scripts/detect_shots.py"
    # detect_shots.py loads the shot detection shared with the Blender bridge from next to itself.
    cp "${ROOT_DIR}/BlenderAddon/shot_review_bridge/shot_detection.py" "${RESOURCES_DIR}/Scripts/shot_detection.py"
fi
if [[ -f "${ROOT_DIR}/Tools/render_shot.py" ]]; then
    cp "${ROOT_DIR}/Tools/render_shot.py" "${RESOURCES_DIR}/Scripts/render_shot.py"
fi

# Render PC: the packer, the vendored Blender Asset Tracer wheel, and the files to install on the render PC.
# The render-pc files are listed by name on purpose: the rest of Tools/render-pc/ is not part of the app.
cp "${ROOT_DIR}/Tools/pack_for_render_pc.py" "${RESOURCES_DIR}/Scripts/pack_for_render_pc.py"
mkdir -p "${RESOURCES_DIR}/Scripts/vendor" "${RESOURCES_DIR}/Scripts/render-pc"
cp "${ROOT_DIR}/Tools/vendor/blender_asset_tracer-2.1.0-py3-none-any.whl" "${RESOURCES_DIR}/Scripts/vendor/"
cp "${ROOT_DIR}/Tools/vendor/README.md" "${RESOURCES_DIR}/Scripts/vendor/"
for render_pc_file in "Install Shot Review Jobs.cmd" "install-shotreview-jobs.ps1" "shotreview_render.js" "shotreview_cleanup.js"; do
    cp "${ROOT_DIR}/Tools/render-pc/${render_pc_file}" "${RESOURCES_DIR}/Scripts/render-pc/${render_pc_file}"
done

# Bundle Claude skill
if [[ -f "${ROOT_DIR}/Skill/shot-review/SKILL.md" ]]; then
    mkdir -p "${RESOURCES_DIR}/Skill/shot-review"
    cp "${ROOT_DIR}/Skill/shot-review/SKILL.md" "${RESOURCES_DIR}/Skill/shot-review/SKILL.md"
fi

# Build and include bundled Blender bridge extension zip.
if [[ -x "${ROOT_DIR}/BlenderAddon/build_zip.sh" ]]; then
    echo "==> Building Blender bridge extension zip..."
    "${ROOT_DIR}/BlenderAddon/build_zip.sh" "${ROOT_DIR}/build/shot_review_bridge.zip"
fi
if [[ -f "${ROOT_DIR}/build/shot_review_bridge.zip" ]]; then
    cp "${ROOT_DIR}/build/shot_review_bridge.zip" "${RESOURCES_DIR}/shot_review_bridge.zip"
fi

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Shot Review</string>
    <key>CFBundleExecutable</key>
    <string>ShotReview</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.duvanprieto.shotreview</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Shot Review</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.video</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Shot Review listens while your film plays, when you turn voice notes on, and writes what you say as draft notes on the frames you were watching.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Shot Review connects to your render PC to send renders and bring frames back.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleURLName</key>
            <string>com.duvanprieto.shotreview.url</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>shotreview</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Blender Project</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>org.blenderfoundation.blend</string>
            </array>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeDescription</key>
            <string>Blender Project</string>
            <key>UTTypeIdentifier</key>
            <string>org.blenderfoundation.blend</string>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>blend</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Sign with a stable identity when this Mac has one, so the app keeps the same identity across
# builds (a firewall such as Little Snitch then doesn't ask again after every rebuild).
# SHOTREVIEW_SIGN_IDENTITY overrides the choice; "-" forces ad-hoc.
SIGN_IDENTITY="${SHOTREVIEW_SIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)"
fi
if [[ -z "${SIGN_IDENTITY}" ]]; then
    SIGN_IDENTITY="-"
fi

# The helper is signed on its own, without entitlements. The app is signed after it (not with
# --deep, which would hand the helper the app's entitlements) and gets the microphone
# entitlement that voice notes need under the Hardened Runtime.
ENTITLEMENTS="${ROOT_DIR}/Tools/ShotReview.entitlements"
if [[ ! -f "${ENTITLEMENTS}" ]]; then
    echo "error: missing ${ENTITLEMENTS}" >&2
    exit 1
fi

sign_app() {
    local identity="$1"
    codesign --force --options runtime --sign "${identity}" "${MACOS_DIR}/shotreview-mcp" \
        && codesign --force --options runtime --entitlements "${ENTITLEMENTS}" --sign "${identity}" "${APP_BUNDLE}"
}

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "==> Code signing (ad-hoc + Hardened Runtime)..."
    sign_app "-"
else
    echo "==> Code signing (${SIGN_IDENTITY} + Hardened Runtime)..."
    if ! sign_app "${SIGN_IDENTITY}"; then
        echo "    Signing with ${SIGN_IDENTITY} failed; falling back to ad-hoc." >&2
        sign_app "-"
    fi
fi

echo "==> Built: ${APP_BUNDLE}"
PLIST_CHECK="$(plutil -lint "${CONTENTS_DIR}/Info.plist")"
echo "    ${PLIST_CHECK}"

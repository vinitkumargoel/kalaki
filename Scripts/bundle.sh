#!/usr/bin/env bash
#
# Scripts/bundle.sh — build Kalki.app, a double-clickable macOS application bundle.
#
#   ./Scripts/bundle.sh                 # release build → dist/Kalki.app
#   ./Scripts/bundle.sh --open          # …and launch it
#   ./Scripts/bundle.sh --out build/out # write the bundle somewhere else
#   ./Scripts/bundle.sh --skip-build    # reuse the existing .build/release/Kalki binary
#
# The bundle contains: the release binary, an Info.plist (bundle id, versions,
# LSMinimumSystemVersion), and AppIcon.icns rendered by the binary itself
# (`Kalki --write-iconset`) from the brand mark in Sources/KalkiKit/UI/BrandMark.swift.
# It is ad-hoc code-signed so Gatekeeper lets a locally built app launch.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP_NAME="Kalki"
BUNDLE_ID="com.kalkidb.Kalki"            # matches the Keychain service prefix (com.kalkidb.secrets)
OUT_DIR="dist"
DO_BUILD=1
DO_OPEN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out)        OUT_DIR="$2"; shift 2 ;;
    --skip-build) DO_BUILD=0; shift ;;
    --open)       DO_OPEN=1; shift ;;
    -h|--help)    sed -n '2,16p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "bundle.sh: unknown argument '$1'" >&2; exit 2 ;;
  esac
done

# ---------------------------------------------------------------- version ---
# Marketing version is the single source of truth in Sources/KalkiKit/Support/Launcher.swift.
MARKETING_VERSION="$(sed -n 's/.*static let version = "\([^"]*\)".*/\1/p' \
  Sources/KalkiKit/Support/Launcher.swift | head -1)"
if [[ -z "$MARKETING_VERSION" ]]; then
  echo "bundle.sh: could not read KalkiLauncher.version from Support/Launcher.swift" >&2
  exit 1
fi
# Build number: seconds since 2026-01-01, so it increases monotonically per build.
BUILD_NUMBER="$(( ($(date +%s) - 1767225600) / 60 ))"
MIN_MACOS="14.0"

echo "==> Kalki $MARKETING_VERSION (build $BUILD_NUMBER)"

# ------------------------------------------------------------------ build ---
BIN=".build/release/${APP_NAME}"
if [[ $DO_BUILD -eq 1 ]]; then
  echo "==> swift build -c release"
  swift build -c release
fi
if [[ ! -x "$BIN" ]]; then
  echo "bundle.sh: release binary not found at $BIN (drop --skip-build?)" >&2
  exit 1
fi

APP="${OUT_DIR}/${APP_NAME}.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# ------------------------------------------------------------------- icon ---
# Rendered by the binary we just built, so the bundle needs no checked-in assets
# and — more importantly — the .icns is drawn by the same AppIcon/BrandMark code
# the running app draws its Dock icon with. This script used to carry its own
# copy of the drawing; the copy was never updated when the mark changed, so every
# bundle shipped a stale glyph while the Dock showed the current one.
ICONSET="$(mktemp -d -t kalki-iconset)/AppIcon.iconset"

echo "==> rendering AppIcon.icns from the app's own brand mark"
"$BIN" --write-iconset "$ICONSET" | sed 's/^/    /'
iconutil --convert icns --output "$APP/Contents/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$(dirname "$ICONSET")"

# ------------------------------------------------------------ binary+plist ---
cp "$BIN" "$APP/Contents/MacOS/${APP_NAME}"
chmod +x "$APP/Contents/MacOS/${APP_NAME}"
printf 'APPL????' > "$APP/Contents/PkgInfo"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>              <string>${APP_NAME}</string>
	<key>CFBundleDisplayName</key>       <string>${APP_NAME}</string>
	<key>CFBundleExecutable</key>        <string>${APP_NAME}</string>
	<key>CFBundleIdentifier</key>        <string>${BUNDLE_ID}</string>
	<key>CFBundleShortVersionString</key><string>${MARKETING_VERSION}</string>
	<key>CFBundleVersion</key>           <string>${BUILD_NUMBER}</string>
	<key>CFBundleIconFile</key>          <string>AppIcon</string>
	<key>CFBundlePackageType</key>       <string>APPL</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
	<key>LSMinimumSystemVersion</key>    <string>${MIN_MACOS}</string>
	<key>LSApplicationCategoryType</key> <string>public.app-category.developer-tools</string>
	<key>NSPrincipalClass</key>          <string>NSApplication</string>
	<key>NSHighResolutionCapable</key>   <true/>
	<key>NSSupportsAutomaticTermination</key><false/>
	<key>NSSupportsSuddenTermination</key>   <false/>
	<key>NSHumanReadableCopyright</key>  <string>Kalki — native macOS MongoDB explorer.</string>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist" > /dev/null

# ------------------------------------------------------------------- sign ---
# Ad-hoc signature: enough for a locally built app to launch by double-click.
echo "==> ad-hoc codesign"
codesign --force --sign - --timestamp=none "$APP" 2>&1 | sed 's/^/    /'
codesign --verify --verbose=1 "$APP" 2>&1 | sed 's/^/    /'

echo "==> built $APP"
du -sh "$APP" | sed 's/^/    /'

if [[ $DO_OPEN -eq 1 ]]; then
  echo "==> open $APP"
  open "$APP"
fi

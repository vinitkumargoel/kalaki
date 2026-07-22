#!/usr/bin/env bash
#
# Scripts/bundle.sh — build Kalaki.app, a double-clickable macOS application bundle.
#
#   ./Scripts/bundle.sh                 # release build → dist/Kalaki.app
#   ./Scripts/bundle.sh --open          # …and launch it
#   ./Scripts/bundle.sh --out build/out # write the bundle somewhere else
#   ./Scripts/bundle.sh --skip-build    # reuse the existing .build/release/Kalaki binary
#
# The bundle contains: the release binary, an Info.plist (bundle id, versions,
# LSMinimumSystemVersion), and AppIcon.icns generated from the design's accent
# mark (white "M" on the evergreen #0E6B4E rounded square, PRD §3.1).
# It is ad-hoc code-signed so Gatekeeper lets a locally built app launch.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

APP_NAME="Kalaki"
BUNDLE_ID="app.kalaki.Kalaki"            # matches the Keychain service prefix (app.kalaki.secrets)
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
# Marketing version is the single source of truth in Sources/KalakiKit/Support/Launcher.swift.
MARKETING_VERSION="$(sed -n 's/.*static let version = "\([^"]*\)".*/\1/p' \
  Sources/KalakiKit/Support/Launcher.swift | head -1)"
if [[ -z "$MARKETING_VERSION" ]]; then
  echo "bundle.sh: could not read KalakiLauncher.version from Support/Launcher.swift" >&2
  exit 1
fi
# Build number: seconds since 2026-01-01, so it increases monotonically per build.
BUILD_NUMBER="$(( ($(date +%s) - 1767225600) / 60 ))"
MIN_MACOS="14.0"

echo "==> Kalaki $MARKETING_VERSION (build $BUILD_NUMBER)"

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
# Rendered with AppKit so the bundle needs no checked-in binary assets: the mark
# is drawn from the design tokens themselves.
ICON_SWIFT="$(mktemp -t kalaki-icon).swift"
ICONSET="$(mktemp -d -t kalaki-iconset)/AppIcon.iconset"
mkdir -p "$ICONSET"
cat > "$ICON_SWIFT" <<'SWIFT'
import AppKit
import Foundation

// Design tokens (PRD §3.1): evergreen #0E6B4E square, 13/52 corner radius, white "M".
let evergreen = NSColor(srgbRed: 0x0E / 255.0, green: 0x6B / 255.0, blue: 0x4E / 255.0, alpha: 1)
let evergreenDeep = NSColor(srgbRed: 0x0A / 255.0, green: 0x52 / 255.0, blue: 0x3C / 255.0, alpha: 1)
let outputDirectory = CommandLine.arguments[1]

func drawIcon(pixels: Int) -> Data? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                     pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context

    let side = CGFloat(pixels)
    // macOS Big Sur icon grid: rounded-square content occupies ~80.5% of the canvas.
    let inset = (side - side * 0.805) / 2
    let square = NSRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let radius = square.width * (13.0 / 52.0)   // design: 52pt mark, 13pt radius
    let shape = NSBezierPath(roundedRect: square, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [evergreen, evergreenDeep])
    gradient?.draw(in: shape, angle: -90)

    let glyphSize = square.width * 0.52
    let font = NSFont.systemFont(ofSize: glyphSize, weight: .bold)
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.white,
        .kern: -glyphSize * 0.02,
    ]
    let glyph = NSAttributedString(string: "M", attributes: attributes)
    let glyphBounds = glyph.size()
    glyph.draw(at: NSPoint(x: square.midX - glyphBounds.width / 2,
                           y: square.midY - glyphBounds.height / 2))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

// name → pixel size, per the .iconset contract iconutil expects.
let variants: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, pixels) in variants {
    guard let png = drawIcon(pixels: pixels) else {
        FileHandle.standardError.write(Data("icon: failed to render \(name)\n".utf8))
        exit(1)
    }
    let url = URL(fileURLWithPath: outputDirectory).appendingPathComponent("\(name).png")
    do { try png.write(to: url) } catch {
        FileHandle.standardError.write(Data("icon: \(error)\n".utf8))
        exit(1)
    }
}
SWIFT

echo "==> rendering AppIcon.icns from the design accent mark"
swift "$ICON_SWIFT" "$ICONSET"
iconutil --convert icns --output "$APP/Contents/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$ICON_SWIFT" "$(dirname "$ICONSET")"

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
	<key>NSHumanReadableCopyright</key>  <string>Kalaki — native macOS MongoDB explorer.</string>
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

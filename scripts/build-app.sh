#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="DroidDeck"
APP_BUNDLE="/Applications/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ICONSET_DIR="${PROJECT_DIR}/.build/AppIcon.iconset"
ICON_ICNS="${RESOURCES_DIR}/AppIcon.icns"

echo "▶ Building release binary..."
cd "$PROJECT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/DroidDeck"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "✗ Release binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "▶ Generating native macOS app icon..."
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

/usr/bin/swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let outDir = CommandLine.arguments[1]
let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }

    // Outer macOS squircle background
    let pad = s * 0.08
    let bgRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let corner = s * 0.22
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(red: 0.06, green: 0.14, blue: 0.24, alpha: 1.0),
        CGColor(red: 0.07, green: 0.42, blue: 0.36, alpha: 1.0),
        CGColor(red: 0.16, green: 0.72, blue: 0.48, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: bgRect.minX, y: bgRect.minY),
            end: CGPoint(x: bgRect.maxX, y: bgRect.maxY),
            options: []
        )
    }

    // Subtle top sheen
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.10))
    ctx.fillEllipse(in: CGRect(x: bgRect.minX - s * 0.1, y: bgRect.midY, width: bgRect.width * 1.2, height: bgRect.height * 0.75))
    ctx.restoreGState()

    // Crisp 2x2 multi-instance phone grid
    let gridMargin = s * 0.22
    let gap = s * 0.065
    let tileSize = (s - gridMargin * 2 - gap) / 2.0
    let tileCorner = tileSize * 0.22

    let tileColors: [CGColor] = [
        CGColor(red: 0.98, green: 0.99, blue: 1.00, alpha: 0.96),
        CGColor(red: 0.80, green: 0.98, blue: 0.90, alpha: 0.90),
        CGColor(red: 0.80, green: 0.98, blue: 0.90, alpha: 0.90),
        CGColor(red: 0.25, green: 0.92, blue: 0.56, alpha: 0.98)
    ]

    for idx in 0..<4 {
        let row = idx / 2
        let col = idx % 2
        let x = gridMargin + CGFloat(col) * (tileSize + gap)
        let y = gridMargin + CGFloat(1 - row) * (tileSize + gap)
        let rect = CGRect(x: x, y: y, width: tileSize, height: tileSize)
        let path = CGPath(roundedRect: rect, cornerWidth: tileCorner, cornerHeight: tileCorner, transform: nil)
        ctx.setFillColor(tileColors[idx])
        ctx.addPath(path)
        ctx.fillPath()

        // Mini screen bar inside each tile
        if size >= 64 {
            let barW = tileSize * 0.42
            let barH = max(2, tileSize * 0.08)
            let barRect = CGRect(x: rect.midX - barW / 2, y: rect.minY + tileSize * 0.16, width: barW, height: barH)
            let barPath = CGPath(roundedRect: barRect, cornerWidth: barH / 2, cornerHeight: barH / 2, transform: nil)
            ctx.setFillColor(CGColor(red: 0.06, green: 0.20, blue: 0.24, alpha: 0.35))
            ctx.addPath(barPath)
            ctx.fillPath()
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (name, size) in specs {
    if let data = renderIcon(size: size) {
        try data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    }
}
SWIFT

echo "▶ Assembling ${APP_BUNDLE}..."
# Quit existing manager app gently if running (does NOT kill running emulators)
osascript -e 'tell application "DroidDeck" to quit' >/dev/null 2>&1 || true
osascript -e 'tell application "安卓多开器" to quit' >/dev/null 2>&1 || true
sleep 0.5

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "${MACOS_DIR}/DroidDeck"
chmod +x "${MACOS_DIR}/DroidDeck"

/usr/bin/iconutil -c icns "$ICONSET_DIR" -o "$ICON_ICNS"
rm -rf "$ICONSET_DIR"

cat > "${CONTENTS_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>DroidDeck</string>
    <key>CFBundleExecutable</key>
    <string>DroidDeck</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.droiddeck.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>DroidDeck</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>DroidDeck 需要通过系统事件排列、置顶模拟器窗口以及打开 ADB 终端。</string>
</dict>
</plist>
PLIST

echo "▶ Signing app bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign -vvv "$APP_BUNDLE"

/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "✓ Installed: ${APP_BUNDLE}"

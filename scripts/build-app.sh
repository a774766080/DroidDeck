#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT_DIR="$PROJECT_DIR/scripts"
APP_NAME="DroidDeck"
APP_BUNDLE="/Applications/${APP_NAME}.app"
LOCAL_ONLY=0
if [[ "$#" -eq 1 && "$1" == "--local" ]]; then
  LOCAL_ONLY=1
  APP_BUNDLE="$PROJECT_DIR/dist/$APP_NAME.app"
elif [[ "$#" -ne 0 ]]; then
  print -u2 "Usage: scripts/build-app.sh [--local]"
  exit 2
fi
WORK_DIR="$(mktemp -d -t droiddeck-package)"
trap 'python3 -c "import shutil,sys; shutil.rmtree(sys.argv[1])" "$WORK_DIR"' EXIT
DESTINATION="$APP_BUNDLE"
APP_BUNDLE="$WORK_DIR/$APP_NAME.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ICONSET_DIR="$WORK_DIR/AppIcon.iconset"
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
    let pad = s * 0.088
    let bgRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let corner = bgRect.width * 0.228
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Subtle outer drop shadow for macOS icon depth
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.038, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
    ctx.setFillColor(CGColor(red: 0.05, green: 0.09, blue: 0.14, alpha: 1.0))
    ctx.addPath(bgPath)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    // Deep obsidian-navy to emerald-teal background gradient
    let bgColors = [
        CGColor(red: 0.045, green: 0.075, blue: 0.125, alpha: 1.0),
        CGColor(red: 0.055, green: 0.185, blue: 0.225, alpha: 1.0),
        CGColor(red: 0.050, green: 0.420, blue: 0.365, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: bgRect.minX, y: bgRect.maxY),
            end: CGPoint(x: bgRect.maxX, y: bgRect.minY),
            options: []
        )
    }

    // Soft emerald radial aurora behind the phone
    let auroraColors = [
        CGColor(red: 0.18, green: 0.90, blue: 0.62, alpha: 0.42),
        CGColor(red: 0.05, green: 0.68, blue: 0.72, alpha: 0.12),
        CGColor(red: 0.05, green: 0.20, blue: 0.26, alpha: 0.0)
    ] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: auroraColors, locations: [0.0, 0.55, 1.0]) {
        let center = CGPoint(x: bgRect.midX, y: bgRect.midY + s * 0.04)
        ctx.drawRadialGradient(
            radial,
            startCenter: center, startRadius: s * 0.02,
            endCenter: center, endRadius: bgRect.width * 0.58,
            options: []
        )
    }

    // Top-left subtle glass highlight
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.06))
    ctx.fillEllipse(in: CGRect(x: bgRect.minX - s * 0.12, y: bgRect.midY + s * 0.06, width: bgRect.width * 1.24, height: bgRect.height * 0.62))
    ctx.restoreGState()

    // Crisp 1px inner rim light on icon edge
    ctx.saveGState()
    let rimInset = max(0.75, s * 0.006)
    let rimRect = bgRect.insetBy(dx: rimInset, dy: rimInset)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: corner - rimInset, cornerHeight: corner - rimInset, transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.20))
    ctx.setLineWidth(max(1.0, s * 0.011))
    ctx.strokePath()
    ctx.restoreGState()

    // Modern Android smartphone chassis (centered, balanced proportions)
    let phoneW = bgRect.width * 0.50
    let phoneH = bgRect.height * 0.72
    let phoneRect = CGRect(
        x: bgRect.midX - phoneW / 2,
        y: bgRect.midY - phoneH / 2,
        width: phoneW,
        height: phoneH
    )
    let phoneCorner = phoneW * 0.20
    let phonePath = CGPath(roundedRect: phoneRect, cornerWidth: phoneCorner, cornerHeight: phoneCorner, transform: nil)

    // Phone drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.02), blur: s * 0.055, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.48))
    ctx.setFillColor(CGColor(red: 0.08, green: 0.11, blue: 0.15, alpha: 1.0))
    ctx.addPath(phonePath)
    ctx.fillPath()
    ctx.restoreGState()

    // Phone metallic outer body gradient
    ctx.saveGState()
    ctx.addPath(phonePath)
    ctx.clip()
    let chassisColors = [
        CGColor(red: 0.24, green: 0.30, blue: 0.37, alpha: 1.0),
        CGColor(red: 0.11, green: 0.14, blue: 0.19, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: chassisColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: phoneRect.minX, y: phoneRect.maxY),
            end: CGPoint(x: phoneRect.maxX, y: phoneRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Inner bright screen with vibrant emerald-cyan Android glow
    let bezel = max(1.5, phoneW * 0.068)
    let screenRect = phoneRect.insetBy(dx: bezel, dy: bezel)
    let screenCorner = max(2.0, phoneCorner - bezel * 0.85)
    let screenPath = CGPath(roundedRect: screenRect, cornerWidth: screenCorner, cornerHeight: screenCorner, transform: nil)

    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()
    let screenColors = [
        CGColor(red: 0.05, green: 0.56, blue: 0.52, alpha: 1.0),
        CGColor(red: 0.12, green: 0.82, blue: 0.52, alpha: 1.0),
        CGColor(red: 0.26, green: 0.92, blue: 0.62, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: screenColors, locations: [0.0, 0.58, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: screenRect.minX, y: screenRect.minY),
            end: CGPoint(x: screenRect.maxX, y: screenRect.maxY),
            options: []
        )
    }
    // Subtle diagonal glass glare across screen
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    let glare = CGMutablePath()
    glare.move(to: CGPoint(x: screenRect.minX, y: screenRect.maxY))
    glare.addLine(to: CGPoint(x: screenRect.maxX, y: screenRect.maxY))
    glare.addLine(to: CGPoint(x: screenRect.maxX, y: screenRect.midY + screenRect.height * 0.12))
    glare.addLine(to: CGPoint(x: screenRect.minX, y: screenRect.midY - screenRect.height * 0.06))
    glare.closeSubpath()
    ctx.addPath(glare)
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp phone frame highlight
    ctx.saveGState()
    ctx.addPath(phonePath)
    ctx.setStrokeColor(CGColor(red: 0.85, green: 0.96, blue: 0.94, alpha: 0.45))
    ctx.setLineWidth(max(0.8, s * 0.010))
    ctx.strokePath()
    ctx.restoreGState()

    // Clean modern Android robot head silhouette centered on the screen (CoreGraphics y points up)
    let cx = screenRect.midX
    let headRadius = screenRect.width * 0.34
    let headBaseY = screenRect.midY - headRadius * 0.24

    // Two iconic antennae
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.97))
    ctx.setLineWidth(max(1.4, headRadius * 0.155))
    ctx.setLineCap(.round)
    let antAngle: CGFloat = .pi / 3.15 // ~57 degrees from horizontal
    for sign in [-1.0, 1.0] as [CGFloat] {
        let startX = cx + sign * cos(antAngle) * (headRadius * 0.78)
        let startY = headBaseY + sin(antAngle) * (headRadius * 0.78)
        let endX = cx + sign * cos(antAngle) * (headRadius * 1.36)
        let endY = headBaseY + sin(antAngle) * (headRadius * 1.36)
        ctx.move(to: CGPoint(x: startX, y: startY))
        ctx.addLine(to: CGPoint(x: endX, y: endY))
        ctx.strokePath()
    }
    ctx.restoreGState()

    // Semicircle head dome with softly rounded bottom corners
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.025, color: CGColor(red: 0.02, green: 0.24, blue: 0.18, alpha: 0.28))
    let headPath = CGMutablePath()
    headPath.addArc(center: CGPoint(x: cx, y: headBaseY), radius: headRadius, startAngle: 0, endAngle: .pi, clockwise: false)
    headPath.closeSubpath()
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.98))
    ctx.addPath(headPath)
    ctx.fillPath()
    ctx.restoreGState()

    // Two eyes punched cleanly in deep emerald
    let eyeR = max(1.0, headRadius * 0.125)
    let eyeOffsetX = headRadius * 0.42
    let eyeY = headBaseY + headRadius * 0.44
    ctx.setFillColor(CGColor(red: 0.05, green: 0.44, blue: 0.36, alpha: 1.0))
    for sign in [-1.0, 1.0] as [CGFloat] {
        let eyeRect = CGRect(x: cx + sign * eyeOffsetX - eyeR, y: eyeY - eyeR, width: eyeR * 2, height: eyeR * 2)
        ctx.fillEllipse(in: eyeRect)
    }

    // Minimal home indicator bar at bottom of screen
    if size >= 48 {
        let indW = screenRect.width * 0.38
        let indH = max(1.8, screenRect.height * 0.024)
        let indRect = CGRect(x: cx - indW / 2, y: screenRect.minY + screenRect.height * 0.07, width: indW, height: indH)
        let indPath = CGPath(roundedRect: indRect, cornerWidth: indH / 2, cornerHeight: indH / 2, transform: nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.78))
        ctx.addPath(indPath)
        ctx.fillPath()
    }

    // Subtle top speaker pill on phone bezel
    if size >= 64 {
        let spkW = screenRect.width * 0.24
        let spkH = max(1.6, screenRect.height * 0.018)
        let spkRect = CGRect(x: cx - spkW / 2, y: screenRect.maxY - screenRect.height * 0.065, width: spkW, height: spkH)
        let spkPath = CGPath(roundedRect: spkRect, cornerWidth: spkH / 2, cornerHeight: spkH / 2, transform: nil)
        ctx.setFillColor(CGColor(red: 0.03, green: 0.16, blue: 0.16, alpha: 0.35))
        ctx.addPath(spkPath)
        ctx.fillPath()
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
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "${MACOS_DIR}/DroidDeck"
chmod +x "${MACOS_DIR}/DroidDeck"

# Bundle trimmed Google Emulator + ADB runtime if prepared (or auto-prepare from local SDK)
RUNTIME_SRC="${PROJECT_DIR}/Runtime"
if [[ ! -x "${RUNTIME_SRC}/emulator/emulator" || ! -x "${RUNTIME_SRC}/platform-tools/adb" ]]; then
  if [[ -x "$HOME/Library/Android/sdk/emulator/emulator" && -x "$HOME/Library/Android/sdk/platform-tools/adb" ]]; then
    echo "▶ Auto-preparing bundled runtime from ~/Library/Android/sdk..."
    "${PROJECT_DIR}/scripts/prepare-runtime.sh" "$HOME/Library/Android/sdk"
  fi
fi

if [[ -x "${RUNTIME_SRC}/emulator/emulator" && -x "${RUNTIME_SRC}/platform-tools/adb" ]]; then
  echo "▶ Embedding bundled runtime into App Resources..."
  mkdir -p "${RESOURCES_DIR}/Runtime"
  /bin/cp -c -pR "${RUNTIME_SRC}/emulator" "${RESOURCES_DIR}/Runtime/emulator" 2>/dev/null || /bin/cp -pR "${RUNTIME_SRC}/emulator" "${RESOURCES_DIR}/Runtime/emulator"
  /bin/cp -c -pR "${RUNTIME_SRC}/platform-tools" "${RESOURCES_DIR}/Runtime/platform-tools" 2>/dev/null || /bin/cp -pR "${RUNTIME_SRC}/platform-tools" "${RESOURCES_DIR}/Runtime/platform-tools"
else
  echo "⚠ 未找到内置 Runtime，打包后的应用将回退使用本机外部 Android SDK。"
fi

/usr/bin/iconutil -c icns "$ICONSET_DIR" -o "$ICON_ICNS"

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
    <key>CFBundleURLTypes</key>
    <array><dict>
        <key>CFBundleURLName</key><string>com.droiddeck.open</string>
        <key>CFBundleURLSchemes</key><array><string>droiddeck</string></array>
    </dict></array>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key><string>Android APK package</string>
        <key>CFBundleTypeRole</key><string>Editor</string>
        <key>LSHandlerRank</key><string>Owner</string>
        <key>LSItemContentTypes</key><array>
            <string>public.archive.apk</string>
            <string>com.android.apk</string>
        </array>
        <key>CFBundleTypeExtensions</key><array><string>apk</string></array>
        <key>CFBundleTypeMIMETypes</key><array><string>application/vnd.android.package-archive</string></array>
    </dict></array>
    <key>UTImportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key><string>com.android.apk</string>
        <key>UTTypeDescription</key><string>Android APK package</string>
        <key>UTTypeConformsTo</key><array><string>public.data</string></array>
        <key>UTTypeTagSpecification</key><dict>
            <key>public.filename-extension</key><string>apk</string>
            <key>public.mime-type</key><string>application/vnd.android.package-archive</string>
        </dict>
    </dict></array>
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

echo "▶ Signing app bundle (preserving embedded runtime Google signatures & hypervisor entitlements)..."
codesign --force --sign - "$APP_BUNDLE"
codesign -vvv "$APP_BUNDLE"

APP_BUNDLE="$DESTINATION"
mkdir -p "$(dirname "$APP_BUNDLE")"
if (( ! LOCAL_ONLY )); then
  osascript -e 'if application "DroidDeck" is running then tell application "DroidDeck" to quit' >/dev/null 2>&1 || true
  osascript -e 'if application "安卓多开器" is running then tell application "安卓多开器" to quit' >/dev/null 2>&1 || true
  sleep 0.5
fi

if [[ -e "$APP_BUNDLE" ]]; then
  [[ -d "$APP_BUNDLE" && ! -L "$APP_BUNDLE" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_BUNDLE/Contents/Info.plist")" == com.droiddeck.app ]] || {
    print -u2 "Refusing to replace an unrelated app at $APP_BUNDLE"
    exit 1
  }
  mv "$APP_BUNDLE" "$WORK_DIR/previous.app"
fi
if ! mv "$WORK_DIR/$APP_NAME.app" "$APP_BUNDLE"; then
  if [[ -d "$WORK_DIR/previous.app" ]]; then
    mv "$WORK_DIR/previous.app" "$APP_BUNDLE" || { trap - EXIT; print -u2 "Previous app saved in $WORK_DIR"; }
  fi
  exit 1
fi
if (( LOCAL_ONLY )); then
  echo "✓ Built $APP_BUNDLE"
  exit 0
fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP_BUNDLE" >/dev/null 2>&1 || true
if [[ -x "$SCRIPT_DIR/set-default-apk-handler" ]]; then
  "$SCRIPT_DIR/set-default-apk-handler" "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

echo "✓ Installed: ${APP_BUNDLE}"

#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT/build"
APP_NAME="FanSymphony.app"
APP_BUNDLE="$BUILD_DIR/$APP_NAME"
INSTALL_APP="/Applications/$APP_NAME"
DMG_STAGING="$BUILD_DIR/dmg_stage"
DESKTOP_DMG="$HOME/Desktop/FanSymphony.dmg"

rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "=== 1. Generating AppIcon.icns ==="
ICONSET="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
swift - "$ICONSET" <<'SWIFT'
import AppKit
import Foundation

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
func renderIcon(px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let rect = NSRect(x: 0, y: 0, width: px, height: px)
    let r = CGFloat(px) * 0.22
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.06, green: 0.11, blue: 0.18, alpha: 1.0),
        NSColor(calibratedRed: 0.09, green: 0.22, blue: 0.30, alpha: 1.0)
    ])!
    grad.draw(in: bgPath, angle: -45)

    // Draw concentric acoustic wave + tuning waveform
    let center = NSPoint(x: Double(px) * 0.5, y: Double(px) * 0.5)
    for mult in [0.36, 0.25] {
        let rad = Double(px) * mult
        let circle = NSBezierPath(ovalIn: NSRect(x: center.x - rad, y: center.y - rad, width: rad * 2, height: rad * 2))
        circle.lineWidth = max(2.0, CGFloat(px) * 0.025)
        NSColor(calibratedRed: 0.18, green: 0.85, blue: 0.95, alpha: 0.45).setStroke()
        circle.stroke()
    }
    let wave = NSBezierPath()
    let steps = 48
    for i in 0...steps {
        let u = Double(i) / Double(steps)
        let x = Double(px) * (0.16 + 0.68 * u)
        let env = sin(u * .pi)
        let y = Double(px) * (0.5 + 0.22 * env * sin(u * 4.0 * .pi))
        if i == 0 { wave.move(to: NSPoint(x: x, y: y)) }
        else { wave.line(to: NSPoint(x: x, y: y)) }
    }
    wave.lineWidth = max(2.5, CGFloat(px) * 0.045)
    wave.lineCapStyle = .round
    wave.lineJoinStyle = .round
    NSColor(calibratedRed: 0.25, green: 0.95, blue: 0.85, alpha: 1.0).setStroke()
    wave.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png")
]
for (px, name) in specs {
    try renderIcon(px: px).write(to: outDir.appendingPathComponent(name))
}
SWIFT
iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "=== 2. Compiling Native SwiftUI Binary (arm64, Swift 5 mode) ==="
swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 \
  -parse-as-library \
  -framework SwiftUI -framework AppKit -framework AVFoundation -framework Accelerate -framework CoreAudio \
  "$ROOT/Sources/DSP/AcousticEngine.swift" \
  "$ROOT/Sources/Audio/MicCapture.swift" \
  "$ROOT/Sources/Remote/FleetSSHBridge.swift" \
  "$ROOT/Sources/Remote/NetworkDiscovery.swift" \
  "$ROOT/Sources/UI/DeviceDiscoverySheet.swift" \
  "$ROOT/Sources/UI/FanSymphonyApp.swift" \
  -o "$APP_BUNDLE/Contents/MacOS/FanSymphony"

cp "$ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [ -n "${FANSYMPHONY_BUNDLE_ID:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $FANSYMPHONY_BUNDLE_ID" "$APP_BUNDLE/Contents/Info.plist"
fi
plutil -lint "$APP_BUNDLE/Contents/Info.plist"

echo "=== 3. Signing & Verifying App Bundle ==="
SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development:" | head -n 1 | awk -F'"' '{print $2}' || true)
if [ -n "$SIGN_ID" ]; then
  echo "Using persistent identity: $SIGN_ID"
  codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE" || codesign --force --deep --sign - "$APP_BUNDLE"
else
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "=== 4. Installing to /Applications/FanSymphony.app ==="
if [ -w /Applications ]; then
  rm -rf "$INSTALL_APP"
  ditto "$APP_BUNDLE" "$INSTALL_APP"
  echo "Installed: $INSTALL_APP"
else
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$APP_NAME"
  ditto "$APP_BUNDLE" "$HOME/Applications/$APP_NAME"
  echo "Installed: $HOME/Applications/$APP_NAME"
fi

echo "=== 5. Packaging FanSymphony.dmg ==="
rm -rf "$DMG_STAGING" "$DESKTOP_DMG"
mkdir -p "$DMG_STAGING"
ditto "$APP_BUNDLE" "$DMG_STAGING/$APP_NAME"
ln -s /Applications "$DMG_STAGING/Applications"
hdiutil create -volname "FanSymphony" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DESKTOP_DMG"
echo "DMG created: $DESKTOP_DMG"
ls -lh "$DESKTOP_DMG"

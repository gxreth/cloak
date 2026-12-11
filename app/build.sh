#!/bin/bash
# Builds Cloak.app and Cloak.dmg.   Usage: app/build.sh [output-dir]
# Needs Xcode (or the Command Line Tools). No Apple Developer account: the app is
# ad-hoc signed, so macOS asks once on first open (right-click > Open).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
OUT="${1:-$ROOT/dist}"
WORK="$(mktemp -d)"
VERSION=$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$ROOT/cloak")
APP="$WORK/Cloak.app"

echo "==> Compiling (cloak engine $VERSION)"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/menubar"
swiftc -parse-as-library -O -target arm64-apple-macos26 -Xlinker -stack_size -Xlinker 0x4000000 "$HERE/CloakApp.swift" -o "$WORK/Cloak-arm64"
swiftc -parse-as-library -O -target x86_64-apple-macos26 -Xlinker -stack_size -Xlinker 0x4000000 "$HERE/CloakApp.swift" -o "$WORK/Cloak-x86_64"
lipo -create "$WORK/Cloak-arm64" "$WORK/Cloak-x86_64" -output "$APP/Contents/MacOS/Cloak"

echo "==> Icon"
cat > "$WORK/icon.swift" <<'EOF'
import AppKit
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let rect = NSRect(x: 80, y: 80, width: size - 160, height: size - 160)
let path = NSBezierPath(roundedRect: rect, xRadius: 190, yRadius: 190)
NSGradient(colors: [NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.22, alpha: 1),
                    NSColor(calibratedRed: 0.32, green: 0.16, blue: 0.52, alpha: 1)])!.draw(in: path, angle: -60)
let cfg = NSImage.SymbolConfiguration(pointSize: 520, weight: .semibold)
    .applying(.init(paletteColors: [NSColor(calibratedRed: 0.55, green: 1.0, blue: 0.75, alpha: 1)]))
if let sym = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let s = sym.size
    sym.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2, width: s.width, height: s.height))
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
EOF
swiftc "$WORK/icon.swift" -o "$WORK/mkicon" && "$WORK/mkicon" "$WORK/icon.png"
mkdir "$WORK/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

echo "==> Bundle"
cp "$ROOT/cloak" "$ROOT/install.sh" "$ROOT/uninstall.sh" "$ROOT/README.md" "$APP/Contents/Resources/"
cp "$ROOT/menubar/cloak.5s.sh" "$APP/Contents/Resources/menubar/"
chmod 755 "$APP/Contents/Resources/cloak" "$APP/Contents/Resources/install.sh" "$APP/Contents/Resources/uninstall.sh"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Cloak</string>
  <key>CFBundleDisplayName</key><string>Cloak</string>
  <key>CFBundleIdentifier</key><string>local.cloak.app</string>
  <key>CFBundleExecutable</key><string>Cloak</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Cloak asks for your password to change firewall and VPN settings.</string>
</dict></plist>
EOF
codesign --force --deep -s - "$APP"
codesign --verify --deep "$APP"

echo "==> Disk image"
STAGE="$WORK/dmg"; mkdir "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/READ ME FIRST.txt" <<EOF
Cloak $VERSION

1. Drag Cloak into Applications.
2. Open it with RIGHT-CLICK > Open the first time (it is not signed by Apple,
   so macOS asks once). Or: System Settings > Privacy & Security > Open Anyway.
3. If the app says components are missing, run in Terminal:
      brew install wireguard-tools tor
4. Click "Install engine" (or "Update engine") and enter your Mac password.
5. Click "Import configs..." and choose your WireGuard .conf files.

If the internet ever stops working: open Cloak and click "Turn off",
or run  sudo cloak off  in Terminal.
EOF
mkdir -p "$OUT"
rm -f "$OUT/Cloak.dmg"
hdiutil create -volname "Cloak $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT/Cloak.dmg" >/dev/null
rm -rf "$OUT/Cloak.app"; cp -R "$APP" "$OUT/"
rm -rf "$WORK"
echo "==> Done: $OUT/Cloak.dmg"

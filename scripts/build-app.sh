#!/bin/bash
# Local developer build. Not notarized or intended for redistribution.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)/Watcher"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/watcher-app.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Watcher.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" dist
install -m 644 Resources/Watcher.icns "$app/Contents/Resources/Watcher.icns"
install -m 755 "$bin" "$app/Contents/MacOS/Watcher"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Watcher</string>
<key>CFBundleDisplayName</key><string>Watcher</string>
<key>CFBundleExecutable</key><string>Watcher</string>
<key>CFBundleIdentifier</key><string>com.deichler.watcher</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Watcher</string>
<key>NSLocalNetworkUsageDescription</key><string>Read the model list from the server you configure.</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleShortVersionString</key><string>0.4.0</string>
<key>CFBundleVersion</key><string>5</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
dest="dist/Watcher.app"
if [ -e "$dest" ]; then
    echo "Move the existing $dest aside before rebuilding." >&2
    exit 1
fi
/usr/bin/ditto "$app" "$dest"
echo "Built $dest. Double-click it in Finder."

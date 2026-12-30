#!/bin/zsh
# Builds dist/Whiteboard.app and dist/Whiteboard-VERSION.zip for other people's Macs (Apple silicon and Intel, macOS 13+).
# SIGN="Developer ID Application: …" signs it properly; without it the app is ad-hoc signed and macOS asks people to allow it.
set -e
cd ${0:A:h}/..; V=${1:-0.1.0}; A=dist/Whiteboard.app; C=$A/Contents
[[ -d dist ]] && mv dist "$(mktemp -d)/"
mkdir -p $C/MacOS $C/Resources
for arch in arm64 x86_64; do swiftc -O -target $arch-apple-macos13.0 -o dist/wb-$arch whiteboard.swift & done; wait
lipo -create dist/wb-arm64 dist/wb-x86_64 -output $C/MacOS/whiteboard; rm dist/wb-arm64 dist/wb-x86_64
cp package/welcome.html package/AGENTS.md LICENSE $C/Resources/
cat > $C/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Whiteboard</string><key>CFBundleIdentifier</key><string>ca.zacfinkelstein.whiteboard</string>
<key>CFBundleExecutable</key><string>whiteboard</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$V</string><key>CFBundleVersion</key><string>$V</string>
<key>LSMinimumSystemVersion</key><string>13.0</string><key>LSUIElement</key><true/><key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
icon=../letter-icons/glass; t=$(mktemp -d); ditto "$icon/Whiteboard.icon" $t/Whiteboard.icon; mkdir $t/o
xcrun actool $t/Whiteboard.icon --compile $t/o --app-icon Whiteboard --platform macosx --target-device mac --minimum-deployment-target 13.0 --output-partial-info-plist $t/p.plist > $t/log 2>&1 || { cat $t/log; exit 1; }
cp $t/o/Assets.car $t/o/Whiteboard.icns $C/Resources/
plutil -replace CFBundleIconName -string Whiteboard $C/Info.plist; plutil -replace CFBundleIconFile -string Whiteboard $C/Info.plist
codesign -f -o runtime -s "${SIGN:--}" $A
# nothing personal may ship (the license name and bundle id are meant to be there)
if grep -rlaE "/Users/$USER|~/Notes|Zac\b" $C --exclude=LICENSE; then echo "stopped: personal text in the app"; exit 1; fi
ditto -c -k --keepParent $A dist/Whiteboard-$V.zip; shasum -a 256 dist/Whiteboard-$V.zip; codesign --verify --strict $A && lipo -archs $C/MacOS/whiteboard

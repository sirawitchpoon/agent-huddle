#!/bin/zsh
# Builds dist/AgentHuddle.app. The hook program ships inside it; the app copies it into place when it starts.
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release --product AgentHuddleApp
swift build -c release --product huddle-hook
bin="$(swift build -c release --show-bin-path)"
app="dist/AgentHuddle.app"
# A copy that was opened can carry an icon in its folder, and codesign refuses such a bundle.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
# The icon for macOS 26 and later, and an .icns for the older ones. What it prints is a report, also when all is well.
xcrun actool Resources/AppIcon.icon --compile "$app/Contents/Resources" --app-icon AppIcon --platform macosx \
  --minimum-deployment-target 15.0 --output-partial-info-plist "$(mktemp -t huddle-icon)" >/dev/null
# install(1) replaces the file instead of writing into it, so a running copy keeps its own code.
install -m 755 "$bin/AgentHuddleApp" "$app/Contents/MacOS/AgentHuddle"
install -m 755 "$bin/huddle-hook" "$app/Contents/Helpers/huddle-hook"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.poonlabs.agent-huddle</string>
  <key>CFBundleName</key><string>Agent Huddle</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>AgentHuddle</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/Helpers/huddle-hook"
codesign --force --sign - "$app"
echo "$PWD/$app"

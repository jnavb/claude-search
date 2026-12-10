#!/bin/bash
# Builds, installs to ~/Applications and starts ClaudeSearch at login (LaunchAgent).
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
DEST="$HOME/Applications/ClaudeSearch.app"
PLIST="$HOME/Library/LaunchAgents/local.claude-search.plist"
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
pkill -x ClaudeSearch 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R build/ClaudeSearch.app "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.claude-search</string>
  <key>ProgramArguments</key><array><string>$DEST/Contents/MacOS/ClaudeSearch</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict></plist>
PL
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "installed $DEST and started it (LaunchAgent local.claude-search)"

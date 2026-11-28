#!/bin/sh
# Builds "Claude Limits.app", a menu bar item that shows each Claude account's plan limits.
# Usage: menubar/build.sh [output folder, default ~/Applications]
set -eu

root=$(cd "$(dirname "$0")" && pwd)
out=${1:-"$HOME/Applications"}
app="$out/Claude Limits.app"

# An app started at login has a bare PATH, so record where bun and claude are now.
bun=$(command -v bun) || { echo "bun is not installed" >&2; exit 1; }
claude=$(command -v claude) || { echo "Claude Code is not installed" >&2; exit 1; }

swift build -c release --package-path "$root"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$root/.build/release/ClaudeLimits" "$app/Contents/MacOS/ClaudeLimits"
# The shader for the bar of an account in use. Without it the panel shows plain bars.
xcrun metal -c "$root/Sources/Sweep.metal" -o "$root/.build/Sweep.air"
xcrun metallib "$root/.build/Sweep.air" -o "$app/Contents/Resources/default.metallib"
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>ClaudeLimits</string>
  <key>CFBundleIdentifier</key><string>dev.vogel.claude-limits</string>
  <key>CFBundleName</key><string>Claude Limits</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>ClaudePath</key><string>$claude</string>
  <key>LimitsCommand</key>
  <array>
    <string>/usr/bin/env</string>
    <string>PATH=$(dirname "$bun"):$(dirname "$claude"):/usr/bin:/bin</string>
    <string>$bun</string>
    <string>$root/limits.ts</string>
  </array>
</dict>
</plist>
EOF
codesign --force --sign - "$app"

# Start the app at login, and again if it crashes. Quitting it from its panel keeps it quit until the next login.
label=dev.vogel.claude-limits
agent="$HOME/Library/LaunchAgents/$label.plist"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$agent" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array><string>$app/Contents/MacOS/ClaudeLimits</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
EOF
launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
pkill -x ClaudeLimits 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$agent"
echo "$app"

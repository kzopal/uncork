#!/bin/bash
# Builds Uncork.app on a Mac and puts it in ~/Applications (--app-only: leaves it in build/).
# Needs only Apple's command line tools.
set -euo pipefail
cd "$(dirname "$0")"
[ "$(uname)" = Darwin ] || { echo "Run this on the Mac."; exit 1; }
xcrun --find swift >/dev/null 2>&1 || { echo "First run: xcode-select --install"; exit 1; }
swift build -c release --product UncorkApp
swift build -c release --product uncork-cli
bin=$(swift build -c release --show-bin-path)
app=build/Uncork.app
rm -rf build
mkdir -p "$app/Contents/MacOS"
cp "$bin/UncorkApp" "$app/Contents/MacOS/Uncork"
cp "$bin/uncork-cli" "$app/Contents/MacOS/uncork-cli"
cp Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/MacOS/uncork-cli"
codesign --force --sign - "$app"
[ "${1:-}" = --app-only ] && { echo "Done: $app"; exit 0; }
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/Uncork.app"
cp -R "$app" "$HOME/Applications/"
echo "Done: ~/Applications/Uncork.app"
open "$HOME/Applications/Uncork.app"

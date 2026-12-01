#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=dist/DeckLive.app
mkdir -p "$app/Contents/MacOS"
install -m 755 "$bin/DeckLive" "$app/Contents/MacOS/DeckLive"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s\n' "$app"

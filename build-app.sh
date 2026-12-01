#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=dist/DeckLive.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/DeckLive" "$app/Contents/MacOS/DeckLive"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
install -m 644 Sources/DeckLive/Resources/DeckLive.decklivetiles "$app/Contents/Resources/DeckLive.decklivetiles"
codesign --force --sign - "$app"
printf '%s\n' "$app"

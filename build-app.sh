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

icon_work=$(mktemp -d)
trap 'rm -rf "$icon_work"' EXIT
iconset="$icon_work/DeckLive.iconset"
mkdir "$iconset"
icon_source=Sources/DeckLive/Resources/DeckLive.png
for size in 16 32 128 256 512; do
    retina=$((size * 2))
    sips -z "$size" "$size" "$icon_source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina" "$retina" "$icon_source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/DeckLive.icns"

codesign --force --sign - "$app"
printf '%s\n' "$app"

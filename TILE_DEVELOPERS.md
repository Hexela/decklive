# Create tiles for DeckLive

A tile pack is one UTF-8 JSON file ending in `.decklivetiles`. It defines displays for the Live S’s 90 × 90 touch keys. DeckLive draws the tiles and users choose what happens when each key is pressed. Your macOS app can publish a short live value to a tile or ship a static tile with no app-side code.

## Install and test

1. Start with [Studio.decklivetiles](Examples/Studio.decklivetiles). Set the pack ID to a reverse-DNS identifier you control and give each tile a permanent ID.
2. Open **Tile Packs… → Install…** in DeckLive and select your file. DeckLive copies the definitions into its settings, so you can move or delete the downloaded file afterwards.
3. Select a touch key and choose your tile in **Display**. Choose a key action separately. For example, set **Action → Open application** to launch your app. The assigned tile stays visible when you change its action. Choosing an app on a blank key supplies a default app icon and name.
4. To update a pack, install the new file and confirm **Replace**. Keep the pack and tile IDs unchanged to preserve assignments. To remove it, choose the pack in **Tile Packs… → Uninstall…**. Assigned tiles show a placeholder. Choose another display to replace the assignment, or reinstall the same IDs to restore it.

## Manifest fields

| Field | Meaning |
| --- | --- |
| `schemaVersion` | Required integer. Use `1`. |
| `id` | Required pack ID. Use lowercase reverse-DNS components such as `com.example.studio`. Each component starts with a lowercase ASCII letter and contains up to 40 lowercase ASCII letters, digits or hyphens. The whole ID is at most 96 bytes. `org.decklive.builtin` is reserved. |
| `name` | Required display name, up to 40 characters. |
| `tiles` | Required array of 1–32 tile objects. Each tile ID must be unique within the pack. |

| Tile field | Meaning |
| --- | --- |
| `id` | Required permanent tile ID. Use the same rules as a single pack ID component. |
| `name` | Required picker name, up to 32 characters. |
| `kind` | Required. Use `label` for a caption and optional icon, or `liveText` for a large value and caption. |
| `label` | Optional on-device caption, up to 20 characters. Defaults to the tile’s name. Short captions display best. |
| `symbol` | Optional SF Symbols name available on the user’s Mac. Shown in the editor and on a `label` tile. |
| `color` | Optional background. Choose `graphite`, `blue`, `green`, `purple`, `red` or `amber`. Defaults to graphite. |

Keep the full file within 64 KiB. Text fields are single-line. The [bundled DeckLive pack](Sources/DeckLive/Resources/DeckLive.decklivetiles) uses the same manifest and includes the analogue clock, rain, temperature and Moon phase. Those built-in kinds use renderer and data code that ships with DeckLive.

## Publish a live value

For a `liveText` tile, write a JSON object such as `{"value":"124"}` to:

```text
~/Library/Application Support/DeckLive/TileFeeds/<pack-id>/<tile-id>.json
```

Create the directory from your app and write the file atomically. For example, from an app with write access to the user’s Application Support directory:

```swift
import Foundation

let folder = URL.applicationSupportDirectory
    .appending(path: "DeckLive/TileFeeds/com.example.studio")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let data = try JSONEncoder().encode(["value": "124"])
try data.write(to: folder.appending(path: "tempo.json"), options: .atomic)
```

The value can be up to 12 characters, with the full feed file at most 4 KiB. DeckLive checks feeds about every five seconds while their tiles are displayed on a connected deck. A missing or invalid feed displays **Waiting…**. Publish when the value changes. Delete your feed when its value should no longer be shown. Pack removal stops DeckLive reading the feed. Your app owns the feed file.

Sandboxed publishers need user-granted write access to the shared location. Their own container’s Application Support directory is private to the publisher. Static tiles work without file publishing.

## Scope

Packs contain display data. DeckLive loads no third-party executable code and makes no network requests on a pack’s behalf. Your app handles its own data collection and publishes the resulting text.

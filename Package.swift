// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DeckLive",
    platforms: [.macOS(.v15)],
    targets: [.executableTarget(name: "DeckLive", resources: [
        .copy("Resources/DeckLive.decklivetiles"),
        .copy("Resources/DeckLive.png"),
    ])]
)

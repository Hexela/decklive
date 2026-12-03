import AppKit
import Darwin

enum TileKind: String, Codable {
    case label, liveText, clock, rainfall, temperature, moon, date, solar, calendar, music

    var isWeather: Bool { self == .rainfall || self == .temperature }
}

struct PackTile: Codable {
    let id: String
    let name: String
    let kind: TileKind
    let label: String?
    let symbol: String?
    let color: String?

    var colorIndex: Int { DeckColor.names.firstIndex { $0.lowercased() == color } ?? 0 }
}

struct TilePack: Codable {
    static let builtInID = "org.decklive.builtin"
    static let fileExtension = "decklivetiles"
    static let byteLimit = 65_536

    let schemaVersion: Int
    let id: String
    let name: String
    let tiles: [PackTile]

    struct Invalid: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    @MainActor
    static func read(from url: URL, bundled: Bool = false) throws -> Self {
        guard let data = readFile(url, limit: byteLimit) else {
            throw Invalid(reason: "Tile packs must be readable JSON files of at most 64 KB.")
        }
        let pack: Self
        do { pack = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw Invalid(reason: "The file does not match the DeckLive tile pack format.") }
        try pack.validate(bundled: bundled)
        return pack
    }

    @MainActor
    func validate(bundled: Bool = false) throws {
        guard schemaVersion == 1 else { throw Invalid(reason: "This version of DeckLive supports tile pack schema 1.") }
        let packID = id.split(separator: ".", omittingEmptySubsequences: false)
        guard id.utf8.count <= 96, packID.count >= 2, packID.allSatisfy({ Self.validIdentifier(String($0)) }),
              bundled == (id == Self.builtInID) else {
            throw Invalid(reason: "Use a unique reverse-DNS pack ID. The DeckLive built-in ID is reserved.")
        }
        guard Self.validText(name, max: 40), (1...32).contains(tiles.count),
              Set(tiles.map(\.id)).count == tiles.count else {
            throw Invalid(reason: "A pack needs a name and 1–32 tiles with unique IDs.")
        }
        for tile in tiles {
            guard Self.validIdentifier(tile.id), Self.validText(tile.name, max: 32),
                  tile.label.map({ Self.validText($0, max: 20) }) ?? true,
                  tile.color.map({ color in DeckColor.names.contains { $0.lowercased() == color } }) ?? true,
                  tile.symbol.map({ $0.utf8.count <= 80 && NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }) ?? true else {
                throw Invalid(reason: "Tile “\(tile.id)” has an invalid ID, name, label, symbol, or color.")
            }
            guard bundled || [.label, .liveText].contains(tile.kind) else {
                throw Invalid(reason: "Third-party tiles must use the label or liveText kind.")
            }
        }
    }

    private static func validIdentifier(_ value: String) -> Bool {
        guard (1...40).contains(value.utf8.count), let first = value.utf8.first, (97...122).contains(first) else { return false }
        return value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    private static func validText(_ value: String, max: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            value.count <= max && value.utf8.count <= max * 8 &&
            value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    func reference(for tile: PackTile) -> String { "\(id)/\(tile.id)" }

    static func liveValue(at url: URL) -> String? {
        struct Feed: Decodable { let value: String }
        guard let data = readFile(url, limit: 4096),
              let value = try? JSONDecoder().decode(Feed.self, from: data).value,
              Self.validText(value, max: 12) else { return nil }
        return value
    }

    private static func readFile(_ url: URL, limit: Int) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              (1...off_t(limit)).contains(info.st_size),
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }
}

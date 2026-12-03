import Foundation

struct MusicTile: Equatable, Sendable {
    enum State: String {
        case idle, playing, paused, unavailable, permission
    }

    var state: State = .idle
    var track = ""
    var artwork: Data?

    private static let queue = DispatchQueue(label: "DeckLive.Music")

    static func read(previous: Self, toggle: Bool = false) async -> Self {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: snapshot(previous: previous, toggle: toggle))
            }
        }
    }

    private static func snapshot(previous: Self, toggle: Bool) -> Self {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return Self(state: .unavailable) }
        defer { try? FileManager.default.removeItem(at: folder) }

        let artworkURL = folder.appending(path: "artwork")
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script, "--", toggle ? "toggle" : "read", artworkURL.path,
                             previous.artwork == nil ? "" : previous.track]
        process.standardOutput = output
        process.standardError = output
        do { try process.run() }
        catch { return Self(state: .unavailable) }
        let response = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            return Self(state: response.contains("(-1743)") ? .permission : .unavailable)
        }

        let reply = response.hasSuffix("\n") ? response.dropLast() : response[...]
        let fields = reply.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = fields.first, let state = State(rawValue: String(first)) else {
            return Self(state: .unavailable)
        }
        guard fields.count == 2 else { return Self(state: state) }
        let track = String(fields[1])
        let artwork = (track == previous.track ? previous.artwork : nil) ?? (try? Data(contentsOf: artworkURL))
        return Self(state: state, track: track, artwork: artwork)
    }

    private static let script = """
        on run argv
            set operation to item 1 of argv
            set artworkPath to item 2 of argv
            set cachedTrack to item 3 of argv
            if application id "com.apple.Music" is not running then return "idle"
            tell application id "com.apple.Music"
                with timeout of 3 seconds
                    if operation is "toggle" then playpause
                    set playbackState to player state
                    if playbackState is stopped then return "idle"
                    set stateName to "playing"
                    if playbackState is paused then set stateName to "paused"
                    set playingTrack to current track
                    set trackID to ""
                    try
                        set trackID to persistent ID of playingTrack as text
                    end try
                    set trackKey to trackID & linefeed & (name of playingTrack as text) & linefeed & (artist of playingTrack as text) & linefeed & (album of playingTrack as text)
                    if trackKey is not cachedTrack then
                        try
                            set imageBytes to raw data of artwork 1 of playingTrack
                            my saveArtwork(imageBytes, artworkPath)
                        end try
                    end if
                end timeout
            end tell
            return stateName & linefeed & trackKey
        end run

        on saveArtwork(imageBytes, artworkPath)
            set artworkFile to open for access (POSIX file artworkPath) with write permission
            try
                write imageBytes to artworkFile
            on error
                close access artworkFile
                return
            end try
            close access artworkFile
        end saveArtwork
        """
}

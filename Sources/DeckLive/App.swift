import AppKit
import Carbon.HIToolbox
import EventKit
import ApplicationServices
import CoreGraphics
import UniformTypeIdentifiers

@main
@MainActor
final class DeckApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var library = ProfileLibrary.initial()
    private var activeID: UUID?
    private var editingID: UUID?
    private var frontApp: String?
    private var selected: Control = .tile(0)
    private var loadFailed = false
    private var storageURL = ProfileLibrary.location
    private var window: NSWindow!
    private var menuItem: NSStatusItem!
    private var statusMenu: NSMenu?
    private var driver: LiveSDriver!
    private var pendingDisplay: Task<Void, Never>?
    private var revision: UInt64 = 0
    private var displayTimer: Timer?
    private var dateTimer: Timer?
    private lazy var calendarStore: EKEventStore = {
        let store = EKEventStore()
        NotificationCenter.default.addObserver(self, selector: #selector(calendarStoreChanged),
                                               name: .EKEventStoreChanged, object: nil)
        return store
    }()
    private var calendarSnapshot: (tile: CalendarTile, refreshAt: Date)?
    private var calendarPixels: (tile: CalendarTile, pixels: [UInt8])?
    private var musicTile = MusicTile()
    private var musicPixels: [UInt8]?
    private var musicVisible = false
    private var musicRequestInFlight = false
    private var pendingMusicPresses = 0
    private var nextMusicRead = Date.distantPast
    private var calendarInspectorAccess: Bool?
    private var requestingCalendarAccess = false
    private var solarDay: (day: Date, location: WeatherLocation, results: SolarDay)?
    private var solarPixels: (minute: Int, pixels: [UInt8])?
    private var datePixels: (day: Date, pixels: [UInt8])?
    private var weatherTask: Task<Void, Never>?
    private var forecast: (data: WeatherForecast, fetchedAt: Date)?
    private var nextWeatherRequest = Date.distantPast
    private var moonPixels: (phase: MoonPhase, pixels: [UInt8])?
    private var weatherPixels: [TileKind: (face: WeatherTile, pixels: [UInt8])] = [:]
    private var builtInPack: TilePack?
    private var tileCatalog: [String: PackTile] = [:]
    private var liveValues: [String: String] = [:]
    private var liveReferences: Set<String> = []
    private var nextLiveRead = Date.distantPast
    private var livePixels: [String: (value: String, pixels: [UInt8])] = [:]
    private var connected = false
    private var displaySleepTimer: Timer?
    private var mainDisplayAsleep = false
    private var manualLightsOff = false
    private var keepLightsOnDuringSleep = false

    private var lightsOff: Bool {
        library.brightness == 0 || manualLightsOff || (library.lightsFollowMainDisplay == true && mainDisplayAsleep && !keepLightsOnDuringSleep)
    }
    private var tileCache: [TileStyle: [UInt8]] = [:]
    private var connection = "Looking for Live S…"
    private var notice = ""
    private let setPicker = NSPopUpButton()
    private let status = NSTextField(labelWithString: "")
    private let activeLabel = NSTextField(labelWithString: "")
    private let brightnessSlider = NSSlider()
    private let brightnessValue = NSTextField(labelWithString: "")
    private let editPanel = NSStackView()
    private let inspectorScroll = NSScrollView()
    private lazy var deleteSetButton = button("Delete…", #selector(deleteSet))
    private lazy var activateSetButton = button("Activate", #selector(useEditedSet))
    private let follow = NSButton(checkboxWithTitle: "Follow active app", target: nil, action: nil)
    private var controls: [NSButton: Control] = [:]
    private var nameField: NSTextField?
    private var tileFace: NSPopUpButton?
    private var labelField: NSTextField?
    private var symbolPicker: NSPopUpButton?
    private var tileColor: NSPopUpButton?
    private var lightPicker: NSPopUpButton?
    private var kindPicker: NSPopUpButton?
    private var valueField: NSTextField?
    private var destinationPicker: NSPopUpButton?

    private struct AppTilePreset {
        let appName: String
        let action: DeckAction
    }

    private static let appTilePresets = [
        "\(TilePack.builtInID)/logic-play": AppTilePreset(
            appName: "Logic Pro",
            action: DeckAction(kind: .shortcut,
                               shortcut: Shortcut(code: UInt16(kVK_ANSI_KeypadEnter), modifiers: CGEventFlags.maskNumericPad.rawValue,
                                                  name: "Keypad Enter", application: "com.apple.logic10"))
        ),
        "\(TilePack.builtInID)/music": AppTilePreset(
            appName: "Apple Music",
            action: DeckAction(kind: .musicPlayPause)
        )
    ]

    private static let symbols: [(symbol: String, name: String)] = [
        ("", "No icon"),
        ("folder", "Folder"),
        ("arrow.right", "Right arrow"),
        ("play.fill", "Play"),
        ("pause.fill", "Pause"),
        ("stop.fill", "Stop"),
        ("backward.fill", "Rewind"),
        ("forward.fill", "Fast forward"),
        ("speaker.wave.2", "Speaker"),
        ("speaker.slash", "Mute"),
        ("mic", "Microphone"),
        ("camera", "Camera"),
        ("gearshape", "Gear"),
        ("keyboard", "Keyboard"),
        ("scissors", "Scissors"),
        ("doc.on.doc", "Copy"),
        ("clipboard", "Clipboard"),
        ("magnifyingglass", "Search"),
        ("star", "Star"),
        ("moon", "Moon"),
        ("sun.max", "Sun"),
        ("music.note", "Music note"),
        ("link", "Link"),
        ("terminal", "Terminal"),
        ("globe", "Globe"),
        ("rectangle.on.rectangle", "Overlapping windows"),
    ]

    static func main() {
        let app = NSApplication.shared
        let delegate = DeckApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "DeckLive", withExtension: "icns")
            ?? Bundle.module.url(forResource: "DeckLive", withExtension: "png"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }

        let arguments = ProcessInfo.processInfo.arguments.dropFirst()
        let testPort = arguments.count == 2 && arguments.first == "--test-port" ? arguments.last : nil
        if testPort != nil { storageURL = FileManager.default.temporaryDirectory.appending(path: "DeckLive-\(UUID())/profiles.json") }
        do {
            let url = storageURL
            if FileManager.default.fileExists(atPath: url.path) {
                let saved = try JSONDecoder().decode(ProfileLibrary.self, from: Data(contentsOf: url))
                if saved.sets.isEmpty || Set(saved.sets.map(\.id)).count != saved.sets.count { throw CocoaError(.fileReadCorruptFile) }
                library = saved
                library.migrateTileDisplays()
                if !library.sets.contains(where: { $0.id == library.manual }) { library.manual = library.sets[0].id }
            }
        } catch {
            loadFailed = true
            notice = "The profile file could not be read. Changes are temporary."
        }

        do {
            let manifest = Bundle.main.url(forResource: "DeckLive", withExtension: TilePack.fileExtension)
                ?? Bundle.module.url(forResource: "DeckLive", withExtension: TilePack.fileExtension)
            guard let manifest else { throw CocoaError(.fileNoSuchFile) }
            builtInPack = try TilePack.read(from: manifest, bundled: true)
        } catch {
            notice = "Could not load the built-in tile pack: \(error.localizedDescription)"
        }
        rebuildTileCatalog()

        driver = LiveSDriver(testPort: testPort) { [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
        makeWindow()
        makeMenu()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appActivated(_:)),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            frontApp = app.bundleIdentifier
        }
        setUpDisplaySleepTracking()
        resolveSet()
        let center = NotificationCenter.default
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            center.addObserver(self, selector: #selector(systemDateChanged), name: name, object: nil)
        }
        editingID = activeID
        refresh()
        openEditor()
        Task { await driver.connect() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if let calendarInspectorAccess, calendarInspectorAccess != hasCalendarAccess {
            rebuildInspector()
            invalidateCalendar()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        displayTimer?.invalidate()
        displayTimer = nil
        updateDateTimer(next: nil)
        displaySleepTimer?.invalidate()
        weatherTask?.cancel()
        pendingDisplay?.cancel()
        Task {
            await driver.disconnect()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openEditor()
        return true
    }

    @objc private func openEditor() {
        NSApp.setActivationPolicy(.regular)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        frontApp = app.bundleIdentifier
        resolveSet()
    }

    private var editingIndex: Int { library.sets.firstIndex { $0.id == editingID } ?? 0 }

    private func resolveSet() {
        let automatic = library.followApps && frontApp != nil ? library.sets.first { $0.application == frontApp }?.id : nil
        setActive(automatic ?? library.manual)
    }

    private func setActive(_ id: UUID) {
        guard activeID != id else { return }
        activeID = id
        updateDisplay()
        refreshStatus()
        updateMenu()
    }

    private func activateSet(_ id: UUID) {
        guard library.sets.contains(where: { $0.id == id }) else { return }
        library.manual = id
        save()
        setActive(id)
    }

    @discardableResult
    private func save() -> Bool {
        guard !loadFailed else { return false }
        do {
            let url = storageURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(library).write(to: url, options: .atomic)
            if notice.hasPrefix("Could not save") { notice = "" }
        } catch {
            notice = "Could not save settings: \(error.localizedDescription)"
            refreshStatus()
            return false
        }
        refreshStatus()
        return true
    }

    private func updateDisplay(advanceRevision: Bool = true) {
        guard let set = library.sets.first(where: { $0.id == activeID }) else { return }
        if advanceRevision { revision &+= 1 }
        let date = Date.now
        if lightsOff {
            clearCalendar()
            updateMusicVisibility(false)
            updateDisplayTimer(interval: 0)
            updateDateTimer(next: nil)
            updateLiveValues(for: [], at: date)
            updateWeather(needed: false, at: date)
            sendAppearance(.blackout)
            return
        }
        let references = set.tiles.values.compactMap(\.tileReference)
        let visibleFaces = Set(references.compactMap { tileCatalog[$0]?.kind })
        updateMusicVisibility(connected && visibleFaces.contains(.music))
        let feeds = Set(references.filter { tileCatalog[$0]?.kind == .liveText })
        updateLiveValues(for: connected ? feeds : [], at: date)
        let needsWeather = visibleFaces.contains(where: \.isWeather)
        updateWeather(needed: connected && needsWeather, at: date)
        let freshForecast = forecast.flatMap { date.timeIntervalSince($0.fetchedAt) < 1800 ? $0.data : nil }
        let rain = visibleFaces.contains(.rainfall) ? freshForecast?.rainfall(at: date) : nil
        let temperature = visibleFaces.contains(.temperature) ? freshForecast?.temperature(at: date) : nil
        let animatedRain: Bool
        if case .rain(wet: true, timing: _, phase: _) = rain { animatedRain = true }
        else { animatedRain = false }
        let moon = visibleFaces.contains(.moon) ? MoonPhase(at: date) : nil
        let day = visibleFaces.contains(.date) ? Calendar.autoupdatingCurrent.dateInterval(of: .day, for: date) : nil
        let calendar = visibleFaces.contains(.calendar) && connected ? nextCalendarTile(at: date) : nil
        if calendar == nil { clearCalendar() }
        let deadline = [day?.end, calendarSnapshot?.refreshAt].compactMap { $0 }.min()
        updateDateTimer(next: connected ? deadline : nil)
        let interval: TimeInterval
        if visibleFaces.contains(.clock) || musicVisible || animatedRain { interval = 1 }
        else if !feeds.isEmpty { interval = 5 }
        else if needsWeather && library.weatherLocation != nil { interval = 30 }
        else if visibleFaces.contains(.solar) && library.weatherLocation != nil { interval = 60 }
        else { interval = moon == nil ? 0 : 900 }
        updateDisplayTimer(interval: connected ? interval : 0)
        var clockPixels: [Int: [UInt8]] = [:]
        let tiles = (0..<15).map { index in
            let key = Control.tile(index).key
            var style = set.tiles[key] ?? TileStyle()
            let bundleID = style.iconApplication
            if bundleID == nil, let reference = style.tileReference {
                if let definition = tileCatalog[reference] {
                    style.face = definition.kind
                    if definition.kind != .clock { style.color = definition.colorIndex }
                    if definition.kind == .label || definition.kind == .liveText {
                        style.label = definition.label ?? definition.name
                        style.symbol = definition.symbol ?? ""
                    }
                    if definition.kind == .liveText {
                        let value = liveValues[reference] ?? "Waiting…"
                        if let cached = livePixels[reference], cached.value == value { return cached.pixels }
                        let pixels = TileRenderer.render(style, liveText: value)
                        livePixels[reference] = (value, pixels)
                        return pixels
                    }
                } else {
                    style.face = nil
                    style.label = "Tile removed"
                    style.symbol = "square.dashed"
                    style.color = 0
                }
            }
            if style.face == .clock && bundleID == nil {
                if let cached = clockPixels[style.color] { return cached }
                let pixels = TileRenderer.render(style, at: date)
                clockPixels[style.color] = pixels
                return pixels
            }
            if style.face == .solar, bundleID == nil, let location = library.weatherLocation {
                return renderSolar(style, at: date, location: location)
            }
            if style.face == .music, bundleID == nil {
                if let musicPixels { return musicPixels }
                let pixels = TileRenderer.render(style, music: musicTile)
                musicPixels = pixels
                return pixels
            }
            if style.face == .calendar, bundleID == nil {
                let tile = calendar ?? .permission
                if let cached = calendarPixels, cached.tile == tile { return cached.pixels }
                let pixels = TileRenderer.render(style, calendar: tile)
                calendarPixels = (tile, pixels)
                return pixels
            }
            if style.face == .date, bundleID == nil, let day {
                if let cached = datePixels, cached.day == day.start { return cached.pixels }
                let pixels = TileRenderer.render(style, at: date)
                datePixels = (day.start, pixels)
                return pixels
            }
            if style.face == .moon, bundleID == nil, let moon {
                if let cached = moonPixels, cached.phase == moon { return cached.pixels }
                let pixels = TileRenderer.render(style, moon: moon)
                moonPixels = (moon, pixels)
                return pixels
            }
            if let face = style.face, face.isWeather, bundleID == nil {
                let status = library.weatherLocation == nil ? "Set location" : (weatherTask != nil ? "Loading…" : "Weather unavailable")
                let presentation = (face == .rainfall ? rain : temperature) ?? .message(status)
                if let cached = weatherPixels[face], cached.face == presentation { return cached.pixels }
                let pixels = TileRenderer.render(style, weather: presentation)
                weatherPixels[face] = (presentation, pixels)
                return pixels
            }
            if let cached = tileCache[style] { return cached }
            if tileCache.count >= 45 { tileCache.removeAll(keepingCapacity: true) }
            let icon = bundleID.map { applicationIcon(for: $0) }
            let pixels = TileRenderer.render(style, appIcon: icon)
            tileCache[style] = pixels
            return pixels
        }
        let lights = (0..<4).map { index in
            set.lights[Control.button(index).key].map { DeckColor.rgb($0, brightness: library.brightness) } ?? [0, 0, 0]
        }
        sendAppearance(DeckAppearance(tiles: tiles, lights: lights, brightness: library.brightness))
    }

    private func sendAppearance(_ appearance: DeckAppearance) {
        let version = revision
        pendingDisplay?.cancel()
        pendingDisplay = Task {
            guard !Task.isCancelled else { return }
            await driver.show(appearance, revision: version)
        }
    }

    private func setUpDisplaySleepTracking() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(self, selector: #selector(screenPowerChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(checkMainDisplay),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        updateDisplaySleepTimer()
    }

    private func updateDisplaySleepTimer() {
        displaySleepTimer?.invalidate()
        displaySleepTimer = nil
        guard library.lightsFollowMainDisplay == true else { return }
        let timer = Timer(timeInterval: 5, target: self, selector: #selector(checkMainDisplay), userInfo: nil, repeats: true)
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        displaySleepTimer = timer
        checkMainDisplay()
    }

    @objc nonisolated private func screenPowerChanged(_ notification: Notification) {
        let asleep = notification.name == NSWorkspace.screensDidSleepNotification
        DispatchQueue.main.async { [weak self] in self?.setMainDisplayAsleep(asleep) }
    }

    @objc private func checkMainDisplay() {
        guard library.lightsFollowMainDisplay == true else { return }
        setMainDisplayAsleep(CGDisplayIsAsleep(CGMainDisplayID()) != 0)
    }

    private func setMainDisplayAsleep(_ asleep: Bool) {
        guard mainDisplayAsleep != asleep else { return }
        let wasOff = lightsOff
        mainDisplayAsleep = asleep
        keepLightsOnDuringSleep = false
        if lightsOff != wasOff {
            updateDisplay()
            updateMenu()
            refreshStatus()
        }
    }

    @objc private func toggleDeckLights() {
        if lightsOff {
            if library.brightness == 0 {
                library.restoreBrightness()
                save()
            }
            manualLightsOff = false
            keepLightsOnDuringSleep = mainDisplayAsleep
        } else {
            manualLightsOff = true
            keepLightsOnDuringSleep = false
        }
        updateDisplay()
        updateMenu()
        refreshStatus()
    }

    @objc private func changeBrightness(_ slider: NSSlider) {
        let level = UInt8(clamping: slider.integerValue)
        guard library.brightness != level || (lightsOff && level > 0) else { return }
        if library.brightness != level {
            library.setBrightness(level)
            save()
        }
        manualLightsOff = false
        if level > 0 && mainDisplayAsleep { keepLightsOnDuringSleep = true }
        updateDisplay()
        updateMenu()
        refreshStatus()
    }

    @objc private func toggleFollowDisplaySleep() {
        let previous = library.lightsFollowMainDisplay
        library.lightsFollowMainDisplay = previous != true
        guard save() else {
            library.lightsFollowMainDisplay = previous
            return
        }
        keepLightsOnDuringSleep = false
        updateDisplaySleepTimer()
        updateDisplay()
        updateMenu()
        refreshStatus()
    }

    private func renderSolar(_ style: TileStyle, at date: Date, location: WeatherLocation) -> [UInt8] {
        let calendar = Calendar.autoupdatingCurrent
        guard let day = calendar.dateInterval(of: .day, for: date) else { return TileRenderer.render(style) }
        let results: SolarDay
        if let cached = solarDay, cached.day == day.start, cached.location == location {
            results = cached.results
        } else {
            results = SolarDay(day: day, location: location)
            solarDay = (day.start, location, results)
            solarPixels = nil
        }
        let minute = Int(floor(date.timeIntervalSince1970 / 60))
        if let cached = solarPixels, cached.minute == minute { return cached.pixels }
        let pixels = TileRenderer.render(style, solar: SolarTile(day: results, at: date, location: location))
        solarPixels = (minute, pixels)
        return pixels
    }

    private func updateDisplayTimer(interval: TimeInterval) {
        if displayTimer?.timeInterval == interval { return }
        displayTimer?.invalidate()
        displayTimer = nil
        guard interval > 0 else { return }
        let next = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) + interval)
        let timer = Timer(fireAt: next, interval: interval, target: self, selector: #selector(tickDisplay), userInfo: nil, repeats: true)
        timer.tolerance = interval == 1 ? 0.06 : 2
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
    }

    private func updateDateTimer(next: Date?) {
        if dateTimer?.fireDate == next { return }
        dateTimer?.invalidate()
        dateTimer = nil
        guard let next else { return }
        let timer = Timer(fireAt: next, interval: 0, target: self, selector: #selector(displayDeadlineReached),
                          userInfo: nil, repeats: false)
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        dateTimer = timer
    }

    @objc private func displayDeadlineReached() {
        updateDateTimer(next: nil)
        if connected { updateDisplay(advanceRevision: false) }
    }

    @objc nonisolated private func systemDateChanged() {
        DispatchQueue.main.async { [weak self] in self?.dateSettingsChanged() }
    }

    @objc private func dateSettingsChanged() {
        datePixels = nil
        solarDay = nil
        solarPixels = nil
        clearCalendar()
        updateDateTimer(next: nil)
        if connected { updateDisplay(advanceRevision: false) }
    }

    @objc private func tickDisplay() { updateDisplay(advanceRevision: false) }

    private var hasCalendarAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    private func nextCalendarTile(at now: Date) -> CalendarTile {
        let retry = now.addingTimeInterval(300)
        guard hasCalendarAccess else {
            if let snapshot = calendarSnapshot, snapshot.tile == .permission, snapshot.refreshAt > now {
                return snapshot.tile
            }
            calendarSnapshot = (.permission, retry)
            return .permission
        }
        if let snapshot = calendarSnapshot, snapshot.tile != .permission, snapshot.refreshAt > now {
            return snapshot.tile
        }
        let event = CalendarTile.nextEvent(in: calendarStore, after: now)
        let tile = event.flatMap { CalendarTile(event: $0, now: now) } ?? .empty
        let midnight = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: now)?.end
        let refreshAt = min(event?.startDate ?? retry, midnight ?? retry, retry)
        calendarSnapshot = (tile, refreshAt)
        return tile
    }

    private func clearCalendar() {
        calendarSnapshot = nil
        calendarPixels = nil
    }

    private func invalidateCalendar() {
        clearCalendar()
        if connected { updateDisplay(advanceRevision: false) }
    }

    @objc nonisolated private func calendarStoreChanged() {
        DispatchQueue.main.async { [weak self] in self?.invalidateCalendar() }
    }

    @objc private func allowCalendarAccess() {
        guard !requestingCalendarAccess else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil else {
            notice = "Open the packaged DeckLive app to request Calendar access."
            refreshStatus()
            return
        }
        requestingCalendarAccess = true
        calendarStore.requestFullAccessToEvents { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.requestingCalendarAccess = false
                self.rebuildInspector()
                self.invalidateCalendar()
            }
        }
    }

    private func updateWeather(needed: Bool, at date: Date) {
        guard needed, let location = library.weatherLocation else {
            if let weatherTask {
                weatherTask.cancel()
                self.weatherTask = nil
            }
            return
        }
        guard weatherTask == nil, date >= nextWeatherRequest else { return }
        weatherTask = Task { [weak self] in
            let result = try? await WeatherForecast.fetch(at: location)
            guard !Task.isCancelled, let self else { return }
            let now = Date.now
            self.weatherTask = nil
            if let result { self.forecast = (result, now) }
            self.nextWeatherRequest = now.addingTimeInterval(result == nil ? 120 : 600)
            self.updateDisplay(advanceRevision: false)
        }
    }

    private func updateMusicVisibility(_ visible: Bool) {
        if visible != musicVisible {
            musicVisible = visible
            nextMusicRead = .distantPast
            if !visible {
                musicTile = MusicTile()
                musicPixels = nil
            }
        }
        refreshMusic()
    }

    private func refreshMusic() {
        let toggle = pendingMusicPresses > 0
        guard !musicRequestInFlight, toggle || (musicVisible && Date.now >= nextMusicRead) else { return }
        if toggle { pendingMusicPresses -= 1 }
        musicRequestInFlight = true
        let previous = musicTile
        nextMusicRead = Date.now.addingTimeInterval(0.9)
        Task {
            let current = await MusicTile.read(previous: previous, toggle: toggle)
            musicRequestInFlight = false
            if current.state == .permission { nextMusicRead = Date.now.addingTimeInterval(5) }
            if musicVisible, current != musicTile {
                musicTile = current
                musicPixels = nil
                updateDisplay(advanceRevision: false)
            }
            refreshMusic()
        }
    }

    private func receive(_ event: DriverEvent) {
        switch event {
        case .status(let value, let isConnected):
            connection = value
            connected = isConnected
            if isConnected { updateDisplay(advanceRevision: false) }
            else {
                clearCalendar()
                updateMusicVisibility(false)
                updateDisplayTimer(interval: 0)
                updateDateTimer(next: nil)
                updateLiveValues(for: [], at: .now)
                updateWeather(needed: false, at: .now)
            }
            refreshStatus()
        case .input(let control, let count, let version):
            guard version == revision, let set = library.sets.first(where: { $0.id == activeID }),
                  let action = set.actions[control.key] else { return }
            perform(action, count: count)
        }
    }

    private func perform(_ action: DeckAction, count: Int) {
        switch action.kind {
        case .none: break
        case .shortcut:
            guard let shortcut = action.shortcut else { return }
            var target: NSRunningApplication?
            if let identifier = shortcut.application {
                guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == identifier else { return }
                target = app
            }
            guard AXIsProcessTrusted() else {
                notice = "Allow DeckLive in Privacy & Security → Accessibility to send shortcuts."
                refreshStatus()
                return
            }
            if notice.hasPrefix("Allow DeckLive") { notice = ""; refreshStatus() }
            for _ in 0..<min(count, 32) {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.code, keyDown: down)
                    event?.flags = CGEventFlags(rawValue: shortcut.modifiers)
                    if let target {
                        event?.postToPid(target.processIdentifier)
                    } else {
                        event?.post(tap: .cghidEventTap)
                    }
                }
            }
        case .openApp:
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: action.value) {
                NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in }
            }
        case .openURL:
            if let url = URL(string: action.value), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                NSWorkspace.shared.open(url)
            }
        case .switchSet:
            if let id = UUID(uuidString: action.value) { activateSet(id) }
        case .volumeDown, .volumeUp, .toggleMute:
            let succeeded: Bool
            switch action.kind {
            case .volumeDown: succeeded = SystemVolume.adjust(by: -count)
            case .volumeUp: succeeded = SystemVolume.adjust(by: count)
            default: succeeded = SystemVolume.toggleMute()
            }
            let unavailable = "The current audio output does not support this audio control."
            if !succeeded {
                notice = unavailable
                refreshStatus()
            } else if notice == unavailable {
                notice = ""
                refreshStatus()
            }
        case .musicPlayPause:
            pendingMusicPresses += 1
            refreshMusic()
        case .nextSet:
            if let index = library.sets.firstIndex(where: { $0.id == activeID }) {
                activateSet(library.sets[(index + 1) % library.sets.count].id)
            }
        }
    }

    private func makeWindow() {
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 575)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "DeckLive"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 960, height: 450)
        window.setFrameAutosaveName("DeckLiveEditor")
        window.center()
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        window.contentView = content
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])

        setPicker.target = self
        setPicker.action = #selector(pickSet)
        setPicker.widthAnchor.constraint(equalToConstant: 180).isActive = true
        follow.target = self
        follow.action = #selector(toggleFollow)
        follow.toolTip = "Activate linked sets when you switch apps."
        activateSetButton.bezelStyle = .rounded
        root.addArrangedSubview(row([labeled("Edit set", setPicker), button("New", #selector(addSet)),
                                     button("Duplicate", #selector(duplicateSet)), deleteSetButton,
                                     activateSetButton, follow], spacing: 10))
        activeLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        activeLabel.lineBreakMode = .byTruncatingTail
        activeLabel.widthAnchor.constraint(equalToConstant: 248).isActive = true
        brightnessSlider.minValue = 0
        brightnessSlider.maxValue = Double(LiveSWire.maximumBrightness)
        brightnessSlider.numberOfTickMarks = Int(LiveSWire.maximumBrightness) + 1
        brightnessSlider.allowsTickMarkValuesOnly = true
        brightnessSlider.isContinuous = true
        brightnessSlider.target = self
        brightnessSlider.action = #selector(changeBrightness(_:))
        brightnessSlider.widthAnchor.constraint(equalToConstant: 155).isActive = true
        brightnessValue.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        brightnessValue.widthAnchor.constraint(equalToConstant: 44).isActive = true
        brightnessValue.setAccessibilityElement(false)
        root.addArrangedSubview(row([activeLabel, labeled("Brightness", brightnessSlider, accessibilityTitle: "Deck brightness"),
                                     brightnessValue, button("Tile Packs…", #selector(manageTilePacks))], spacing: 10))
        let divider = NSBox()
        divider.boxType = .separator
        root.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        editPanel.orientation = .vertical
        editPanel.alignment = .leading
        editPanel.spacing = 8
        let document = InspectorDocumentView()
        editPanel.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(editPanel)
        inspectorScroll.documentView = document
        inspectorScroll.drawsBackground = false
        inspectorScroll.hasVerticalScroller = true
        inspectorScroll.verticalScrollElasticity = .none
        document.translatesAutoresizingMaskIntoConstraints = false
        let body = row([makeControlLayout(), inspectorScroll], spacing: 24, alignment: .top)
        body.setClippingResistancePriority(.required, for: .horizontal)
        root.addArrangedSubview(body)
        NSLayoutConstraint.activate([
            body.widthAnchor.constraint(equalTo: root.widthAnchor),
            inspectorScroll.topAnchor.constraint(equalTo: body.topAnchor),
            inspectorScroll.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            document.widthAnchor.constraint(equalTo: inspectorScroll.contentView.widthAnchor),
            editPanel.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 2),
            editPanel.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -4),
            editPanel.topAnchor.constraint(equalTo: document.topAnchor, constant: 2),
            editPanel.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -6)
        ])
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        status.setContentCompressionResistancePriority(.required, for: .vertical)
        let footer = row([status, button("Reconnect", #selector(reconnect))], spacing: 12)
        root.addArrangedSubview(footer)
        footer.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor).isActive = true
        window.initialFirstResponder = setPicker
    }

    private func makeControlLayout() -> NSView {
        let tileSize: CGFloat = 72
        let sideWidth: CGFloat = 106
        let layout = NSStackView()
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 6
        layout.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)

        for index in 0..<3 {
            let left: NSStackView
            if index < 2 {
                let turnLeft = controlButton(.dialLeft(index), width: 28, height: 28)
                turnLeft.title = ""
                turnLeft.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
                let press = controlButton(.dialPress(index), width: 44, height: 44)
                press.bezelStyle = .circular
                press.title = ""
                press.image = NSImage(systemSymbolName: "dial.medium", accessibilityDescription: nil)
                let turnRight = controlButton(.dialRight(index), width: 28, height: 28)
                turnRight.title = ""
                turnRight.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
                left = row([turnLeft, press, turnRight], spacing: 2)
            } else {
                let home = hardwareButton(0)
                left = row([home])
            }

            let leftSlot = NSView()
            left.translatesAutoresizingMaskIntoConstraints = false
            leftSlot.addSubview(left)
            NSLayoutConstraint.activate([
                leftSlot.widthAnchor.constraint(equalToConstant: sideWidth),
                leftSlot.heightAnchor.constraint(equalToConstant: tileSize),
                left.centerXAnchor.constraint(equalTo: leftSlot.centerXAnchor),
                left.centerYAnchor.constraint(equalTo: leftSlot.centerYAnchor)
            ])

            let keys = row((0..<5).map { controlButton(.tile(index * 5 + $0), width: tileSize, height: tileSize) })
            let right = hardwareButton(index + 1)
            layout.addArrangedSubview(row([leftSlot, keys, right], spacing: 12))
        }
        let bezel = NSBox()
        bezel.titlePosition = .noTitle
        bezel.contentViewMargins = .zero
        let interior = NSView()
        bezel.contentView = interior
        layout.translatesAutoresizingMaskIntoConstraints = false
        interior.addSubview(layout)
        NSLayoutConstraint.activate([
            layout.leadingAnchor.constraint(equalTo: interior.leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: interior.trailingAnchor),
            layout.topAnchor.constraint(equalTo: interior.topAnchor),
            layout.bottomAnchor.constraint(equalTo: interior.bottomAnchor),
            bezel.widthAnchor.constraint(equalToConstant: 588),
            bezel.heightAnchor.constraint(equalToConstant: tileSize * 3 + layout.spacing * 2 + 28)
        ])
        return bezel
    }

    private func hardwareButton(_ index: Int) -> NSButton {
        let button = controlButton(.button(index), width: 42, height: 42)
        button.bezelStyle = .circular
        button.title = index == 0 ? "" : String(index)
        if index == 0 { button.image = NSImage(systemSymbolName: "house", accessibilityDescription: nil) }
        return button
    }

    private func row(_ views: [NSView], spacing: CGFloat = 6, alignment: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = alignment
        stack.spacing = spacing
        return stack
    }

    private func labeled(_ title: String, _ control: NSControl, accessibilityTitle: String? = nil) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.setAccessibilityElement(false)
        control.setAccessibilityLabel(accessibilityTitle ?? title)
        return row([label, control])
    }

    private func sectionHeading(_ title: String) -> NSTextField {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        return heading
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    private func controlButton(_ control: Control, width: CGFloat, height: CGFloat) -> NSButton {
        let button = button(control.title, #selector(pickControl(_:)))
        button.bezelStyle = .regularSquare
        button.setButtonType(.pushOnPushOff)
        button.widthAnchor.constraint(equalToConstant: width).isActive = true
        button.heightAnchor.constraint(equalToConstant: height).isActive = true
        button.setAccessibilityLabel(control.title)
        button.toolTip = control.title
        controls[button] = control
        return button
    }

    private func makeMenu() {
        let main = NSMenu()
        let item = NSMenuItem()
        item.submenu = NSMenu(title: "DeckLive")
        item.submenu?.addItem(withTitle: "About DeckLive", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        item.submenu?.addItem(.separator())
        item.submenu?.addItem(withTitle: "Quit DeckLive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(item)
        let edit = NSMenuItem()
        edit.submenu = NSMenu(title: "Edit")
        for (title, selector, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.submenu?.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        main.addItem(edit)
        let device = NSMenuItem()
        device.submenu = NSMenu(title: "Device")
        for (title, action) in [("Reconnect", #selector(reconnect)), ("Tile Packs…", #selector(manageTilePacks))] {
            device.submenu?.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        main.addItem(device)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Editor", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
        menuItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = menuItem.button {
            button.image = NSImage(systemSymbolName: "square.grid.3x3.fill", accessibilityDescription: "DeckLive")
            button.toolTip = "Open DeckLive. Right-click for menu."
            button.target = self
            button.action = #selector(handleStatusClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateMenu()
    }

    private func updateMenu() {
        guard menuItem != nil else { return }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, id: UUID? = nil) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            return item
        }
        _ = add("Open Editor", #selector(openEditor))
        _ = add("Tile Packs…", #selector(manageTilePacks))
        _ = add("Reconnect Device", #selector(reconnect))
        menu.addItem(.separator())
        _ = add(lightsOff ? "Turn Deck Lights On" : "Turn Deck Lights Off", #selector(toggleDeckLights))
        add("Turn Off Deck Lights When Main Display Sleeps", #selector(toggleFollowDisplaySleep)).state =
            library.lightsFollowMainDisplay == true ? .on : .off
        menu.addItem(.separator())
        for set in library.sets {
            add(set.name, #selector(useMenuSet(_:)), id: set.id).state = set.id == activeID ? .on : .off
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit DeckLive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        statusMenu = menu
    }

    @objc private func handleStatusClick(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        guard wantsMenu, let statusMenu else {
            openEditor()
            return
        }
        let lowerEdge = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        statusMenu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: lowerEdge), in: button)
    }

    private func refreshStatus() {
        guard window != nil else { return }
        let name = library.sets.first { $0.id == activeID }?.name ?? "—"
        activeLabel.stringValue = "Active set: \(name)"
        activeLabel.toolTip = activeLabel.stringValue
        activateSetButton.isEnabled = library.sets[editingIndex].id != activeID
        let level = lightsOff ? 0 : library.brightness
        brightnessSlider.integerValue = Int(level)
        brightnessValue.stringValue = level == 0 ? "Off" : "\(level)/\(LiveSWire.maximumBrightness)"
        brightnessSlider.setAccessibilityValueDescription(level == 0 ? "Off" : "\(level) of \(LiveSWire.maximumBrightness)")
        status.stringValue = [connection, notice].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func refresh() {
        setPicker.removeAllItems()
        for (index, item) in library.sets.enumerated() {
            setPicker.menu?.addItem(NSMenuItem(title: item.name, action: nil, keyEquivalent: ""))
            setPicker.item(at: index)?.representedObject = item.id
        }
        setPicker.selectItem(at: editingIndex)
        deleteSetButton.isEnabled = library.sets.count > 1
        follow.state = library.followApps ? .on : .off
        refreshControls()
        rebuildInspector()
        refreshStatus()
        updateMenu()
    }

    private func applicationIcon(for bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }

    private func applicationName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path)
    }

    private func refreshControls() {
        let set = library.sets[editingIndex]
        for (button, control) in controls {
            button.state = selected == control ? .on : .off
            button.setAccessibilityLabel(control.title)
            button.contentTintColor = selected == control ? .controlAccentColor : nil
            if case .button = control, selected != control, let color = set.lights[control.key] {
                button.contentTintColor = DeckColor.color(color)
            }
            if case .tile(let index) = control {
                let style = set.tiles[control.key] ?? TileStyle()
                if let bundleID = style.iconApplication {
                    let icon = applicationIcon(for: bundleID)
                    let preview = icon.copy() as? NSImage ?? icon
                    let label = style.label
                    let side: CGFloat = label.isEmpty ? 42 : 30
                    preview.size = NSSize(width: side, height: side)
                    button.title = String(label.prefix(16))
                    button.image = preview
                    button.imagePosition = label.isEmpty ? .imageOnly : .imageAbove
                    let description = label.isEmpty ? applicationName(for: bundleID) : label
                    button.toolTip = "\(control.title): \(description)"
                    button.setAccessibilityLabel(button.toolTip)
                    button.bezelColor = DeckColor.color(style.color)
                    continue
                }
                button.toolTip = control.title
                if let reference = style.tileReference {
                    let definition = tileCatalog[reference]
                    let name = definition?.name ?? "Tile unavailable"
                    button.title = name
                    button.toolTip = "\(control.title): \(name)"
                    button.setAccessibilityLabel(button.toolTip)
                    button.image = NSImage(systemSymbolName: definition?.symbol ?? "square.dashed", accessibilityDescription: nil)
                    button.imagePosition = .imageAbove
                    button.bezelColor = DeckColor.color(definition?.kind == .clock ? style.color : definition?.colorIndex ?? 0)
                    continue
                }
                button.title = style.label.isEmpty ? (style.symbol.isEmpty ? String(index + 1) : "") : String(style.label.prefix(16))
                let iconName = Self.symbols.first { $0.symbol == style.symbol && !$0.symbol.isEmpty }?.name
                if let description = style.label.isEmpty ? iconName : style.label {
                    button.toolTip = "\(control.title): \(description)"
                    button.setAccessibilityLabel(button.toolTip)
                }
                button.image = style.symbol.isEmpty ? nil : NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)
                button.imagePosition = .imageAbove
                button.bezelColor = style.label.isEmpty && style.symbol.isEmpty ? nil : DeckColor.color(style.color)
            }
        }
    }

    private func field(_ value: String, action: Selector, placeholder: String = "") -> NSTextField {
        let field = NSTextField(string: value)
        field.placeholderString = placeholder
        field.widthAnchor.constraint(equalToConstant: 186).isActive = true
        field.target = self
        field.action = action
        field.cell?.sendsActionOnEndEditing = true
        return field
    }

    private func picker(_ titles: [String], _ selected: Int, action: Selector) -> NSPopUpButton {
        let picker = NSPopUpButton()
        picker.addItems(withTitles: titles)
        if titles.indices.contains(selected) { picker.selectItem(at: selected) }
        picker.target = self
        picker.action = action
        return picker
    }

    private func rebuildInspector() {
        let focusedControl = window.firstResponder as? NSPopUpButton
        let focusLabel = focusedControl?.isDescendant(of: editPanel) == true ? focusedControl?.accessibilityLabel() : nil
        for view in editPanel.arrangedSubviews {
            editPanel.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        tileFace = nil
        labelField = nil
        symbolPicker = nil
        tileColor = nil
        lightPicker = nil
        kindPicker = nil
        valueField = nil
        destinationPicker = nil
        calendarInspectorAccess = nil
        let set = library.sets[editingIndex]
        let app = set.application ?? ""
        let name = field(set.name, action: #selector(renameSet(_:)))
        nameField = name
        editPanel.addArrangedSubview(sectionHeading("Set"))
        editPanel.addArrangedSubview(labeled("Name", name, accessibilityTitle: "Set name"))
        let link = button(app.isEmpty ? "Link set to app…" : "Change linked app…", #selector(linkApp))
        editPanel.addArrangedSubview(app.isEmpty ? link : row([link, button("Clear link", #selector(clearLink))]))
        if !app.isEmpty {
            let appLabel = NSTextField(labelWithString: "Linked app: \(applicationName(for: app))")
            appLabel.toolTip = appLabel.stringValue
            appLabel.lineBreakMode = .byTruncatingMiddle
            appLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
            editPanel.addArrangedSubview(appLabel)
        }

        let heading = sectionHeading(selected.title)
        if let lastSetField = editPanel.arrangedSubviews.last {
            editPanel.setCustomSpacing(16, after: lastSetField)
        }
        editPanel.addArrangedSubview(heading)
        let action = set.actions[selected.key] ?? DeckAction()
        if case .tile = selected {
            let style = set.tiles[selected.key] ?? TileStyle()
            let colors = picker(DeckColor.names, style.color, action: #selector(changeTileColor(_:)))
            tileColor = colors
            let face = makeDisplayPicker(for: style)
            tileFace = face
            editPanel.addArrangedSubview(labeled("Display", face))
            let kind = style.tileReference.flatMap { tileCatalog[$0]?.kind }
            if let identifier = style.iconApplication {
                let name = NSTextField(labelWithString: applicationName(for: identifier))
                name.lineBreakMode = .byTruncatingMiddle
                name.widthAnchor.constraint(lessThanOrEqualToConstant: 145).isActive = true
                editPanel.addArrangedSubview(button("Choose display app…", #selector(chooseIconApp)))
                editPanel.addArrangedSubview(name)
                let label = field(style.label, action: #selector(changeTileLabel(_:)), placeholder: "Optional label")
                labelField = label
                editPanel.addArrangedSubview(labeled("Label", label))
                editPanel.addArrangedSubview(labeled("Background", colors))
            } else if kind?.isWeather == true {
                editPanel.addArrangedSubview(button("Weather location…", #selector(chooseWeatherLocation)))
            } else if kind == .solar {
                editPanel.addArrangedSubview(button("Location…", #selector(chooseWeatherLocation)))
            } else if kind == .calendar {
                calendarInspectorAccess = hasCalendarAccess
                switch EKEventStore.authorizationStatus(for: .event) {
                case .fullAccess:
                    break
                case .notDetermined, .writeOnly:
                    editPanel.addArrangedSubview(button("Allow Calendar Access…", #selector(allowCalendarAccess)))
                default:
                    let help = NSTextField(wrappingLabelWithString: "Allow DeckLive in System Settings → Privacy & Security → Calendars.")
                    help.textColor = .secondaryLabelColor
                    help.widthAnchor.constraint(lessThanOrEqualToConstant: 250).isActive = true
                    editPanel.addArrangedSubview(help)
                }
            } else if kind == .clock {
                editPanel.addArrangedSubview(labeled("Dial color", colors))
            } else if style.tileReference == nil {
                let label = field(style.label, action: #selector(changeTileLabel(_:)), placeholder: "Display label")
                labelField = label
                editPanel.addArrangedSubview(labeled("Label", label))
                let symbols = picker(Self.symbols.map(\.name), Self.symbols.firstIndex { $0.symbol == style.symbol } ?? 0,
                                     action: #selector(changeTileSymbol(_:)))
                symbolPicker = symbols
                for (index, icon) in Self.symbols.enumerated() where !icon.symbol.isEmpty {
                    symbols.item(at: index)?.image = NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil)
                }
                editPanel.addArrangedSubview(labeled("Icon", symbols))
                editPanel.addArrangedSubview(labeled("Background", colors))
            }
        }
        if case .button = selected {
            let light = picker(["Off"] + DeckColor.names, set.lights[selected.key].map { $0 + 1 } ?? 0,
                               action: #selector(changeLight(_:)))
            lightPicker = light
            editPanel.addArrangedSubview(labeled("Light", light))
        }

        let kind = picker(ActionKind.names, action.kind.rawValue, action: #selector(changeKind(_:)))
        kindPicker = kind
        editPanel.addArrangedSubview(labeled("Action", kind))
        switch action.kind {
        case .shortcut:
            let capture = ShortcutButton(title: action.shortcut?.name ?? "Record shortcut…", target: nil, action: nil)
            capture.target = capture
            capture.action = #selector(ShortcutButton.startRecording)
            capture.setAccessibilityLabel("Record shortcut")
            capture.setAccessibilityValue(action.shortcut?.name)
            capture.toolTip = "Press Escape to cancel recording."
            capture.didRecord = { [weak self] shortcut in self?.changeShortcut(shortcut) }
            editPanel.addArrangedSubview(capture)
            if let identifier = action.shortcut?.application {
                let scope = NSTextField(labelWithString: "Only in \(applicationName(for: identifier))")
                scope.lineBreakMode = .byTruncatingTail
                scope.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
                editPanel.addArrangedSubview(scope)
            }
            if !AXIsProcessTrusted() {
                editPanel.addArrangedSubview(button("Allow DeckLive to send shortcuts…", #selector(requestAccessibility)))
            }
        case .openApp:
            let label = NSTextField(labelWithString: action.launchBundleID.map { applicationName(for: $0) } ?? "Choose an application")
            label.lineBreakMode = .byTruncatingMiddle
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
            editPanel.addArrangedSubview(button("Choose app to launch…", #selector(chooseActionApp)))
            if action.launchBundleID != nil { editPanel.addArrangedSubview(label) }
        case .openURL:
            let url = field(action.value, action: #selector(changeURL(_:)), placeholder: "https://example.com")
            valueField = url
            editPanel.addArrangedSubview(labeled("URL", url))
        case .switchSet:
            let destination = NSPopUpButton()
            destination.menu?.addItem(NSMenuItem(title: "Choose a set", action: nil, keyEquivalent: ""))
            for (index, item) in library.sets.enumerated() {
                destination.menu?.addItem(NSMenuItem(title: item.name, action: nil, keyEquivalent: ""))
                destination.item(at: index + 1)?.representedObject = item.id
                if action.value == item.id.uuidString { destination.selectItem(at: index + 1) }
            }
            destination.target = self
            destination.action = #selector(changeDestination(_:))
            destinationPicker = destination
            destination.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
            editPanel.addArrangedSubview(labeled("Destination", destination))
        default: break
        }
        window.recalculateKeyViewLoop()
        if let focusLabel, let replacement = [tileFace, symbolPicker, tileColor, lightPicker, kindPicker, destinationPicker]
            .compactMap({ $0 }).first(where: { $0.accessibilityLabel() == focusLabel }) {
            window.makeFirstResponder(replacement)
        }
    }

    private func mutate(_ change: (inout DeckSet) -> Void, refreshInspector: Bool = true) {
        let index = editingIndex
        change(&library.sets[index])
        save()
        if library.sets[index].id == activeID { updateDisplay() }
        if refreshInspector { refresh() }
    }

    private func editAction(_ change: (inout DeckAction) -> Void) {
        let key = selected.key
        mutate { set in change(&set.actions[key, default: DeckAction()]) }
    }

    @objc private func pickSet() {
        window.endEditing(for: nil)
        editingID = setPicker.selectedItem?.representedObject as? UUID
        refresh()
    }

    @objc private func pickControl(_ sender: NSButton) {
        guard let control = controls[sender] else { return }
        window.makeFirstResponder(sender)
        selected = control
        refreshControls()
        rebuildInspector()
    }

    @objc private func useEditedSet() { activateSet(library.sets[editingIndex].id) }
    @objc private func useMenuSet(_ item: NSMenuItem) { if let id = item.representedObject as? UUID { activateSet(id) } }
    @objc private func reconnect() { Task { await driver.connect() } }
    @objc private func toggleFollow() { library.followApps = follow.state == .on; save(); resolveSet() }

    @objc private func addSet() {
        let set = DeckSet(name: "New Set")
        library.sets.append(set)
        editingID = set.id
        save()
        refresh()
        focusSetName()
    }

    private func focusSetName() {
        inspectorScroll.contentView.scroll(to: .zero)
        inspectorScroll.reflectScrolledClipView(inspectorScroll.contentView)
        nameField?.selectText(nil)
    }

    @objc private func duplicateSet() {
        var set = library.sets[editingIndex]
        let originalID = set.id.uuidString
        set.id = UUID()
        set.name += " Copy"
        set.application = nil
        for key in Array(set.actions.keys) where set.actions[key]?.kind == .switchSet && set.actions[key]?.value == originalID {
            set.actions[key]?.value = set.id.uuidString
        }
        library.sets.append(set)
        editingID = set.id
        save()
        refresh()
        focusSetName()
    }

    @objc private func deleteSet() {
        guard library.sets.count > 1 else { return }
        let id = library.sets[editingIndex].id
        let alert = NSAlert()
        alert.messageText = "Delete “\(library.sets[editingIndex].name)”?"
        alert.informativeText = "This removes the set and any actions that switch to it."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn, let index = library.sets.firstIndex(where: { $0.id == id }) else { return }
        library.sets.remove(at: index)
        for i in library.sets.indices {
            library.sets[i].actions = library.sets[i].actions.filter { $0.value.kind != .switchSet || $0.value.value != id.uuidString }
        }
        if library.manual == id { library.manual = library.sets[0].id }
        editingID = library.manual
        if activeID == id { resolveSet() }
        save()
        refresh()
    }

    @objc private func renameSet(_ sender: NSTextField) {
        guard sender === nameField else { return }
        let name = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != library.sets[editingIndex].name else {
            sender.stringValue = library.sets[editingIndex].name
            return
        }
        let trimmed = String(name.prefix(60))
        sender.stringValue = trimmed
        mutate({ $0.name = trimmed }, refreshInspector: false)
        setPicker.item(at: editingIndex)?.title = trimmed
        updateMenu()
    }

    private var availableTilePacks: [TilePack] {
        (builtInPack.map { [$0] } ?? []) + (library.installedPacks ?? [])
    }

    private func rebuildTileCatalog() {
        tileCatalog.removeAll()
        tileCache.removeAll()
        livePixels.removeAll()
        if let builtInPack {
            for tile in builtInPack.tiles { tileCatalog[builtInPack.reference(for: tile)] = tile }
        }
        for pack in library.installedPacks ?? [] {
            guard (try? pack.validate()) != nil else { continue }
            for tile in pack.tiles { tileCatalog[pack.reference(for: tile)] = tile }
        }
    }

    private func updateLiveValues(for references: Set<String>, at date: Date) {
        guard references != liveReferences || date >= nextLiveRead else { return }
        liveReferences = references
        nextLiveRead = date.addingTimeInterval(5)
        liveValues.removeAll(keepingCapacity: true)
        livePixels = livePixels.filter { references.contains($0.key) }
        let folder = storageURL.deletingLastPathComponent().appending(path: "TileFeeds")
        for reference in references {
            if let value = TilePack.liveValue(at: folder.appending(path: reference + ".json")) {
                liveValues[reference] = value
            }
        }
    }

    private func makeDisplayPicker(for style: TileStyle) -> NSPopUpButton {
        let face = NSPopUpButton(frame: .zero, pullsDown: true)
        let menu = NSMenu()
        let selectedReference = style.tileReference
        let referenceTitle = selectedReference.map { reference in
            let name = tileCatalog[reference]?.name ?? "Tile pack unavailable"
            return Self.appTilePresets[reference].map { "\($0.appName) → \(name)" } ?? name
        }
        let title = style.iconApplication == nil ? referenceTitle ?? "Label and icon" : "App icon and name"
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")

        func addChoice(_ title: String, to menu: NSMenu, reference: String? = nil, isAppIcon: Bool = false) {
            let item = menu.addItem(withTitle: title, action: #selector(changeTileFace(_:)), keyEquivalent: "")
            item.target = self
            item.tag = isAppIcon ? 1 : 0
            item.representedObject = reference
            let isSelected = isAppIcon ? style.iconApplication != nil
                : style.iconApplication == nil && reference == selectedReference
            item.state = isSelected ? .on : .off
        }

        addChoice("Label and icon", to: menu)
        addChoice("App icon and name", to: menu, isAppIcon: true)
        var appMenus: [String: NSMenu] = [:]
        for pack in availableTilePacks {
            for definition in pack.tiles {
                let reference = pack.reference(for: definition)
                if let preset = Self.appTilePresets[reference] {
                    let submenu = appMenus[preset.appName] ?? NSMenu(title: preset.appName)
                    appMenus[preset.appName] = submenu
                    addChoice(definition.name, to: submenu, reference: reference)
                } else {
                    let name = pack.id == TilePack.builtInID ? definition.name : "\(definition.name) — \(pack.name)"
                    addChoice(name, to: menu, reference: reference)
                }
            }
        }
        if let selectedReference, tileCatalog[selectedReference] == nil {
            addChoice("Tile pack unavailable", to: menu, reference: selectedReference)
        }
        if !appMenus.isEmpty { menu.addItem(.separator()) }
        for name in appMenus.keys.sorted() {
            menu.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = appMenus[name]
        }

        face.menu = menu
        face.selectItem(at: 0)
        face.setAccessibilityValue(title)
        face.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        return face
    }

    @objc private func changeTileFace(_ item: NSMenuItem) {
        guard case .tile = selected else { return }
        if item.tag == 1 {
            if library.sets[editingIndex].tiles[selected.key]?.iconApplication == nil { chooseIconApp() }
            return
        }
        let key = selected.key
        let reference = item.representedObject as? String
        let preset = reference.flatMap { Self.appTilePresets[$0] }
        mutate {
            $0.tiles[key, default: TileStyle()].face = nil
            $0.tiles[key, default: TileStyle()].packTile = reference
            $0.tiles[key, default: TileStyle()].iconApplication = nil
            if let preset {
                $0.actions[key] = preset.action
            }
        }
    }

    @objc private func chooseIconApp() {
        guard let application = chooseApplication() else {
            rebuildInspector()
            return
        }
        let key = selected.key
        mutate { $0.tiles[key, default: TileStyle()].showApplication(application.identifier, name: application.name) }
    }

    @objc private func manageTilePacks() {
        while true {
            let packs = library.installedPacks ?? []
            let dialog = NSAlert()
            dialog.messageText = "Tile Packs"
            dialog.informativeText = packs.isEmpty
                ? "Install a .decklivetiles file to add display choices. Built-in tiles are included with DeckLive."
                : "Choose an installed pack to remove, or install a .decklivetiles file."
            dialog.addButton(withTitle: "Done")
            dialog.addButton(withTitle: "Install…").isEnabled = !loadFailed
            let remove = dialog.addButton(withTitle: "Uninstall…")
            remove.isEnabled = !packs.isEmpty && !loadFailed
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 290, height: 28))
            picker.setAccessibilityLabel("Installed tile pack")
            if !packs.isEmpty {
                picker.addItems(withTitles: packs.map { "\($0.name) (\($0.id))" })
                dialog.accessoryView = picker
            }

            switch dialog.runModal() {
            case .alertSecondButtonReturn: installTilePack()
            case .alertThirdButtonReturn:
                let index = picker.indexOfSelectedItem
                guard packs.indices.contains(index) else { continue }
                guard confirmPackChange(title: "Uninstall “\(packs[index].name)”?",
                                        detail: "Its tiles will become unavailable. Reinstalling the pack restores existing assignments.",
                                        buttonTitle: "Uninstall") else { continue }
                var remaining = packs
                remaining.remove(at: index)
                applyPacks(remaining)
            default: return
            }
        }
    }

    private func installTilePack() {
        let panel = NSOpenPanel()
        panel.title = "Install Tile Pack"
        panel.prompt = "Install"
        panel.allowedContentTypes = [UTType(exportedAs: "org.decklive.tile-pack", conformingTo: .json)]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let pack = try TilePack.read(from: url)
            var packs = library.installedPacks ?? []
            if let index = packs.firstIndex(where: { $0.id == pack.id }) {
                guard confirmPackChange(title: "Replace “\(packs[index].name)”?",
                                        detail: "Assignments keep using tiles with matching IDs.",
                                        buttonTitle: "Replace") else { return }
                packs[index] = pack
            } else {
                guard packs.count < 32 else { throw TilePack.Invalid(reason: "DeckLive supports up to 32 installed tile packs.") }
                packs.append(pack)
            }
            applyPacks(packs)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Could not install tile pack"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func confirmPackChange(title: String, detail: String, buttonTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: buttonTitle).hasDestructiveAction = buttonTitle == "Uninstall"
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func applyPacks(_ packs: [TilePack]) {
        let previous = library.installedPacks
        library.installedPacks = packs
        guard save() else {
            library.installedPacks = previous
            let alert = NSAlert()
            alert.messageText = "Could not save tile packs"
            alert.informativeText = notice
            alert.runModal()
            return
        }
        rebuildTileCatalog()
        updateDisplay()
        refresh()
    }

    @objc private func chooseWeatherLocation() {
        let alert = NSAlert()
        alert.messageText = "Tile location"
        alert.informativeText = "Enter coordinates for a city or area. Sunrise and sunset are calculated on this Mac. Weather tiles use the same coordinates to get a forecast from Open-Meteo."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let latitude = NSTextField(string: library.weatherLocation.map { String($0.latitude) } ?? "")
        let longitude = NSTextField(string: library.weatherLocation.map { String($0.longitude) } ?? "")
        latitude.setAccessibilityLabel("Latitude")
        longitude.setAccessibilityLabel("Longitude")
        latitude.placeholderString = "−90 to 90"
        longitude.placeholderString = "−180 to 180"
        let form = NSGridView(views: [
            [NSTextField(labelWithString: "Latitude"), latitude],
            [NSTextField(labelWithString: "Longitude"), longitude]
        ])
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).xPlacement = .fill
        form.frame.size = NSSize(width: 270, height: 56)
        alert.accessoryView = form
        alert.window.initialFirstResponder = latitude

        while alert.runModal() == .alertFirstButtonReturn {
            guard let location = WeatherLocation(latitude: latitude.stringValue, longitude: longitude.stringValue) else {
                alert.informativeText = "Use decimal coordinates. Latitude must be between −90 and 90 and longitude between −180 and 180."
                continue
            }
            guard location != library.weatherLocation else { return }
            weatherTask?.cancel()
            weatherTask = nil
            forecast = nil
            nextWeatherRequest = .distantPast
            library.weatherLocation = location
            save()
            updateDisplay(advanceRevision: false)
            return
        }
    }

    @objc private func changeTileLabel(_ sender: NSTextField) {
        guard sender === labelField else { return }
        let key = selected.key
        let value = String(sender.stringValue.prefix(40))
        guard library.sets[editingIndex].tiles[key]?.label ?? "" != value else { return }
        sender.stringValue = value
        mutate({ $0.tiles[key, default: TileStyle()].label = value }, refreshInspector: false)
        refreshControls()
    }

    @objc private func changeTileSymbol(_ sender: NSPopUpButton) {
        guard sender === symbolPicker, Self.symbols.indices.contains(sender.indexOfSelectedItem) else { return }
        let key = selected.key
        mutate { $0.tiles[key, default: TileStyle()].symbol = Self.symbols[sender.indexOfSelectedItem].symbol }
    }

    @objc private func changeTileColor(_ sender: NSPopUpButton) {
        guard sender === tileColor, sender.indexOfSelectedItem >= 0 else { return }
        let key = selected.key
        mutate { $0.tiles[key, default: TileStyle()].color = sender.indexOfSelectedItem }
    }

    @objc private func changeLight(_ sender: NSPopUpButton) {
        guard sender === lightPicker, sender.indexOfSelectedItem >= 0 else { return }
        let key = selected.key
        mutate { $0.lights[key] = sender.indexOfSelectedItem == 0 ? nil : sender.indexOfSelectedItem - 1 }
    }

    @objc private func changeKind(_ sender: NSPopUpButton) {
        guard sender === kindPicker, let kind = ActionKind(rawValue: sender.indexOfSelectedItem) else { return }
        editAction { $0 = DeckAction(kind: kind) }
    }

    private func changeShortcut(_ shortcut: Shortcut) {
        let key = selected.key
        mutate({ set in
            var replacement = shortcut
            replacement.application = set.actions[key]?.shortcut?.application
            set.actions[key, default: DeckAction()].shortcut = replacement
        }, refreshInspector: false)
    }

    @objc private func changeURL(_ sender: NSTextField) {
        guard sender === valueField else { return }
        let value = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != library.sets[editingIndex].actions[selected.key]?.value else { return }
        if !value.isEmpty {
            guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
                notice = "Enter a complete HTTP or HTTPS URL."
                refreshStatus()
                return
            }
        }
        if notice == "Enter a complete HTTP or HTTPS URL." { notice = "" }
        let key = selected.key
        mutate({ $0.actions[key]?.value = value }, refreshInspector: false)
    }

    @objc private func changeDestination(_ sender: NSPopUpButton) {
        guard sender === destinationPicker else { return }
        editAction { $0.value = (sender.selectedItem?.representedObject as? UUID)?.uuidString ?? "" }
    }

    private func chooseApplication() -> (identifier: String, name: String)? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url,
              let identifier = Bundle(url: url)?.bundleIdentifier else { return nil }
        let displayName = FileManager.default.displayName(atPath: url.path)
        let name = displayName.lowercased().hasSuffix(".app") ? String(displayName.dropLast(4)) : displayName
        return (identifier, name)
    }

    @objc private func linkApp() {
        guard let identifier = chooseApplication()?.identifier else { return }
        let id = library.sets[editingIndex].id
        for i in library.sets.indices where library.sets[i].id != id && library.sets[i].application == identifier {
            library.sets[i].application = nil
        }
        mutate { $0.application = identifier }
        resolveSet()
    }

    @objc private func clearLink() {
        mutate { $0.application = nil }
        resolveSet()
    }

    @objc private func chooseActionApp() {
        guard let application = chooseApplication() else { return }
        let control = selected
        mutate { $0.assignApplication(application.identifier, name: application.name, to: control) }
    }

    @objc private func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}

private final class InspectorDocumentView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class ShortcutButton: NSButton {
    var didRecord: ((Shortcut) -> Void)?
    private var recording = false
    private var original = ""
    private var previousValue: Any?

    override var acceptsFirstResponder: Bool { true }

    @objc func startRecording() {
        guard !recording, window?.makeFirstResponder(self) == true else { return }
        recording = true
        original = title
        previousValue = accessibilityValue()
        title = "Press a shortcut"
        setAccessibilityValue("Recording. Press Escape to cancel.")
    }

    override func resignFirstResponder() -> Bool {
        if recording {
            title = original
            setAccessibilityValue(previousValue)
            recording = false
        }
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if event.keyCode == 53 && modifiers.isEmpty {
            title = original
            setAccessibilityValue(previousValue)
            recording = false
            return
        }
        let names: [UInt16: String] = [36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Escape", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        let key = names[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? ""
        let symbols = [(.control as NSEvent.ModifierFlags, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let prefix = symbols.filter { modifiers.contains($0.0) }.map(\.1).joined()
        let name = prefix + (key.isEmpty || key.unicodeScalars.allSatisfy { $0.value >= 0xf700 && $0.value <= 0xf8ff } ? "Key \(event.keyCode)" : key)
        recording = false
        title = name
        setAccessibilityValue(name)
        didRecord?(Shortcut(code: event.keyCode, modifiers: UInt64(modifiers.rawValue), name: name))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }
}

import AppKit
import CoreGraphics

struct TileStyle: Codable, Hashable {
    var label = ""
    var symbol = ""
    var color = 0
    var face: TileKind?
    var packTile: String?
    var iconApplication: String?

    mutating func showApplication(_ identifier: String, name: String) {
        face = nil
        packTile = nil
        iconApplication = identifier
        label = String(name.prefix(40))
    }

    var tileReference: String? {
        packTile ?? face.map { "\(TilePack.builtInID)/\($0.rawValue)" }
    }
}

enum DeckColor: Int, CaseIterable {
    case graphite, blue, green, purple, red, amber
    static let names = ["Graphite", "Blue", "Green", "Purple", "Red", "Amber"]
    static let values: [[UInt8]] = [[28, 34, 43], [22, 76, 143], [16, 106, 76], [96, 55, 144], [145, 42, 57], [135, 82, 19]]

    static func rgb(_ index: Int, brightness: UInt8 = LiveSWire.maximumBrightness) -> [UInt8] {
        let channels = values[Self(rawValue: index)?.rawValue ?? 0]
        let maximum = Double(LiveSWire.maximumBrightness)
        return channels.map { UInt8((Double($0) * Double(min(brightness, LiveSWire.maximumBrightness)) / maximum).rounded()) }
    }

    static func color(_ index: Int) -> NSColor {
        let rgb = rgb(index)
        return NSColor(srgbRed: Double(rgb[0]) / 255, green: Double(rgb[1]) / 255, blue: Double(rgb[2]) / 255, alpha: 1)
    }
}

struct Shortcut: Codable {
    var code: UInt16
    var modifiers: UInt64
    var name: String
    var application: String?
}

enum ActionKind: Int, Codable, CaseIterable {
    case none, shortcut, openApp, openURL, switchSet, nextSet
    case volumeDown = 6, volumeUp = 7, toggleMute = 8, musicPlayPause = 9
    static let names = ["None", "Keyboard shortcut", "Open application", "Open URL", "Switch to set", "Next set",
                        "Decrease System Volume", "Increase System Volume", "Toggle System Mute", "Apple Music Play/Pause"]
}

struct DeckAction: Codable {
    var kind: ActionKind = .none
    var shortcut: Shortcut?
    var value = ""

    var launchBundleID: String? { kind == .openApp && !value.isEmpty ? value : nil }
}

struct DeckSet: Codable {
    var id = UUID()
    var name: String
    var application: String?
    var tiles: [String: TileStyle] = [:]
    var lights: [String: Int] = [:]
    var actions: [String: DeckAction] = [:]

    mutating func assignApplication(_ identifier: String, name: String, to control: Control) {
        let key = control.key
        actions[key] = DeckAction(kind: .openApp, value: identifier)
        guard case .tile = control else { return }
        var style = tiles[key] ?? TileStyle()
        guard style.tileReference == nil, style.iconApplication == nil,
              style.symbol.isEmpty, style.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        style.showApplication(identifier, name: name)
        tiles[key] = style
    }
}

struct ProfileLibrary: Codable {
    var sets: [DeckSet]
    var manual: UUID
    var followApps = true
    var lightsFollowMainDisplay: Bool?
    var deckBrightness: UInt8?
    var lastLitBrightness: UInt8?

    var brightness: UInt8 { min(deckBrightness ?? LiveSWire.maximumBrightness, LiveSWire.maximumBrightness) }

    mutating func setBrightness(_ level: UInt8) {
        deckBrightness = min(level, LiveSWire.maximumBrightness)
        if brightness > 0 { lastLitBrightness = brightness }
    }

    mutating func restoreBrightness() {
        if brightness == 0 { setBrightness(max(1, lastLitBrightness ?? LiveSWire.maximumBrightness)) }
    }
    var weatherLocation: WeatherLocation?
    var installedPacks: [TilePack]?
    var independentTileDisplays: Bool? = true

    mutating func migrateTileDisplays() {
        guard independentTileDisplays != true else { return }
        for i in sets.indices {
            for index in 0..<15 {
                let key = Control.tile(index).key
                guard let identifier = sets[i].actions[key]?.launchBundleID else { continue }
                var style = sets[i].tiles[key] ?? TileStyle()
                // Retain existing launcher icons unless the key already has a dedicated tile.
                guard style.tileReference == nil, style.iconApplication == nil else { continue }
                style.iconApplication = identifier
                sets[i].tiles[key] = style
            }
        }
        independentTileDisplays = true
    }

    static func initial() -> Self {
        var first = DeckSet(name: "General")
        first.tiles[Control.tile(0).key] = TileStyle(label: "Finder", symbol: "folder", color: 1, iconApplication: "com.apple.finder")
        first.actions[Control.tile(0).key] = DeckAction(kind: .openApp, value: "com.apple.finder")
        first.tiles[Control.tile(4).key] = TileStyle(label: "Next set", symbol: "arrow.right", color: 3)
        first.actions[Control.tile(4).key] = DeckAction(kind: .nextSet)
        first.actions[Control.button(0).key] = DeckAction(kind: .nextSet)
        first.lights[Control.button(0).key] = 3
        var second = DeckSet(name: "Focus")
        second.tiles[Control.tile(4).key] = first.tiles[Control.tile(4).key]
        second.actions[Control.tile(4).key] = DeckAction(kind: .switchSet, value: first.id.uuidString)
        second.actions[Control.button(0).key] = second.actions[Control.tile(4).key]
        second.lights[Control.button(0).key] = 3
        return Self(sets: [first, second], manual: first.id)
    }

    static var location: URL {
        URL.applicationSupportDirectory.appending(path: "DeckLive/profiles.json")
    }
}

@MainActor
enum TileRenderer {
    static func render(_ style: TileStyle, appIcon: NSImage? = nil, weather: WeatherTile? = nil, moon: MoonPhase? = nil, liveText: String? = nil, solar: SolarTile? = nil, calendar: CalendarTile? = nil, music: MusicTile? = nil, at date: Date = .now) -> [UInt8] {
        let size = 90
        let blank = [UInt8](repeating: 0, count: size * size * 2)
        let label = String(style.label.prefix(40))
        let symbol = style.symbol.isEmpty ? nil : NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)
        guard music != nil || calendar != nil || style.face == .solar || style.face == .date || liveText != nil || moon != nil || weather != nil || appIcon != nil || style.face == .clock || !label.isEmpty || symbol != nil else { return blank }
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return blank }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        if let music {
            drawMusic(music)
        } else if let calendar {
            drawCalendar(calendar)
        } else if let moon {
            drawMoon(moon)
        } else if let weather {
            drawWeather(weather, rainfall: style.face == .rainfall)
        } else if style.face == .solar && appIcon == nil {
            drawSolar(solar)
        } else if style.face == .date && appIcon == nil {
            drawDate(date)
        } else if style.face == .clock && appIcon == nil {
            drawClock(color: style.color, date: date)
        } else {
            DeckColor.color(style.color).setFill()
            NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: 86, height: 86), xRadius: 12, yRadius: 12).fill()

            if let liveText {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                paragraph.lineBreakMode = .byTruncatingTail
                let text = liveText as NSString
                var size: CGFloat = 29
                var font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold)
                while size > 11 && text.size(withAttributes: [.font: font]).width > 80 {
                    size -= 1
                    font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold)
                }
                text.draw(in: NSRect(x: 5, y: 33, width: 80, height: 38),
                          withAttributes: [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: paragraph])
            } else if let appIcon {
                let side: CGFloat = label.isEmpty ? 76 : 62
                let rect = NSRect(x: (90 - side) / 2, y: label.isEmpty ? 7 : 23, width: side, height: side)
                appIcon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            } else if let symbol {
                let configured = symbol.withSymbolConfiguration(.init(pointSize: 30, weight: .medium).applying(.init(paletteColors: [.white]))) ?? symbol
                let dimensions = configured.size
                let scale = min(1, 48 / max(dimensions.width, dimensions.height))
                let width = dimensions.width * scale
                let height = dimensions.height * scale
                configured.draw(in: NSRect(x: (90 - width) / 2, y: (label.isEmpty ? 45 : 55) - height / 2, width: width, height: height))
            }
            if !label.isEmpty {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                paragraph.lineBreakMode = .byTruncatingTail
                let hasIcon = appIcon != nil || symbol != nil || liveText != nil
                let font = NSFont.systemFont(ofSize: hasIcon ? 13 : 16, weight: .semibold)
                (label as NSString).draw(in: NSRect(x: 5, y: appIcon != nil ? 4 : (hasIcon ? 10 : 32), width: 80, height: 22),
                                         withAttributes: [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: paragraph])
            }
        }
        var result = blank
        for i in 0..<(size * size) {
            let rgb = i * 4
            let red = UInt16(bytes[rgb] >> 3)
            let green = UInt16(bytes[rgb + 1] >> 2)
            let blue = UInt16(bytes[rgb + 2] >> 3)
            let pixel = red << 11 | green << 5 | blue
            result[2 * i] = UInt8(truncatingIfNeeded: pixel)
            result[2 * i + 1] = UInt8(pixel >> 8)
        }
        return result
    }

    private static func drawMusic(_ tile: MusicTile) {
        let bounds = NSRect(x: 0, y: 0, width: 90, height: 90)
        if let data = tile.artwork, let image = NSImage(data: data),
           image.size.width > 0, image.size.height > 0 {
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                  width: size.width, height: size.height))
        } else {
            DeckColor.color(DeckColor.red.rawValue).setFill()
            bounds.fill()
            if tile.state == .permission || tile.state == .unavailable {
                let message = tile.state == .permission ? "Allow Music access" : "Music unavailable"
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                (message as NSString).draw(in: NSRect(x: 5, y: 23, width: 80, height: 42),
                                          withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                           .foregroundColor: NSColor.white, .paragraphStyle: paragraph])
                return
            }
            if tile.state != .paused {
                drawMusicSymbol("music.note")
            }
        }
        if tile.state == .paused {
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(ovalIn: NSRect(x: 22, y: 22, width: 46, height: 46)).fill()
            drawMusicSymbol("pause.fill")
        }
    }

    private static func drawMusicSymbol(_ name: String) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 27, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        symbol.draw(in: NSRect(x: (90 - symbol.size.width) / 2, y: (90 - symbol.size.height) / 2,
                               width: symbol.size.width, height: symbol.size.height))
    }

    private static func drawCalendar(_ tile: CalendarTile) {
        let face = NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: 86, height: 86), xRadius: 12, yRadius: 12)
        NSColor(srgbRed: 0.17, green: 0.13, blue: 0.34, alpha: 1).setFill()
        face.fill()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        func draw(_ text: String, y: CGFloat, height: CGFloat, size: CGFloat, color: NSColor) {
            (text as NSString).draw(with: NSRect(x: 6, y: y, width: 78, height: height),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                    attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold),
                                                 .foregroundColor: color, .paragraphStyle: paragraph])
        }
        let caption = NSColor(srgbRed: 0.88, green: 0.82, blue: 1, alpha: 1)
        draw(tile.heading, y: 66, height: 17, size: 12, color: caption)
        paragraph.lineBreakMode = .byWordWrapping
        draw(tile.title, y: 22, height: 42, size: 14, color: .white)
        paragraph.lineBreakMode = .byTruncatingTail
        if let detail = tile.detail { draw(detail, y: 5, height: 17, size: 12, color: caption) }
    }

    private static func drawSolar(_ solar: SolarTile?) {
        let face = NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 88, height: 88), xRadius: 8, yRadius: 8)
        let night = NSColor(srgbRed: 0.07, green: 0.12, blue: 0.23, alpha: 1)
        let daylight = NSColor(srgbRed: 0.18, green: 0.47, blue: 0.72, alpha: 1)
        NSGradient(starting: night, ending: solar.map { $0.elevation >= -0.833 } == true ? daylight : .black)?
            .draw(in: face, angle: 90)

        func text(_ value: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor = .white) {
            let string = value as NSString
            var font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            if string.size(withAttributes: [.font: font]).width > 39 && x != 45 {
                font = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .semibold)
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let measured = string.size(withAttributes: attributes)
            string.draw(at: NSPoint(x: x - measured.width / 2, y: y), withAttributes: attributes)
        }

        guard let solar else {
            text("Sunrise & sunset", x: 45, y: 54, size: 10)
            text("Set location", x: 45, y: 29, size: 10)
            return
        }

        let horizon: CGFloat = 51
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 7, y: horizon))
        line.line(to: NSPoint(x: 83, y: horizon))
        line.lineWidth = 1
        NSColor(srgbRed: 0.65, green: 0.75, blue: 0.81, alpha: 1).setStroke()
        line.stroke()

        let offset = 25 * sin(solar.elevation * .pi / 180)
        let sun = NSBezierPath(ovalIn: NSRect(x: 39, y: horizon + offset - 6, width: 12, height: 12))
        if solar.elevation >= -0.833 {
            NSColor(srgbRed: 1, green: 0.81, blue: 0.37, alpha: 1).setFill()
            sun.fill()
        } else {
            NSColor(srgbRed: 0.85, green: 0.67, blue: 0.42, alpha: 1).setStroke()
            sun.lineWidth = 1.5
            sun.stroke()
        }

        let caption = NSColor(srgbRed: 0.70, green: 0.80, blue: 0.92, alpha: 1)
        text("RISE", x: 23, y: 13, size: 8, color: caption)
        text("SET", x: 67, y: 13, size: 8, color: caption)
        text(solar.sunrise, x: 23, y: 2, size: 10)
        text(solar.sunset, x: 67, y: 2, size: 10)
    }

    private static func drawDate(_ date: Date) {
        let face = NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 88, height: 88), xRadius: 8, yRadius: 8)
        NSGradient(starting: NSColor(srgbRed: 0.20, green: 0.09, blue: 0.15, alpha: 1),
                   ending: NSColor(srgbRed: 0.49, green: 0.15, blue: 0.24, alpha: 1))?.draw(in: face, angle: 90)
        let format = Date.FormatStyle(calendar: .autoupdatingCurrent, timeZone: .autoupdatingCurrent)

        func draw(_ text: String, centerY: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
            let string = text as NSString
            var fontSize = size
            var font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            while fontSize > 8 && string.size(withAttributes: [.font: font]).width > 82 {
                fontSize -= 1
                font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: weight)
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let measured = string.size(withAttributes: attributes)
            string.draw(at: CGPoint(x: (90 - measured.width) / 2, y: centerY - measured.height / 2),
                        withAttributes: attributes)
        }

        let caption = NSColor(srgbRed: 1, green: 0.88, blue: 0.91, alpha: 1)
        draw(date.formatted(format.weekday(.wide)), centerY: 77, size: 12, weight: .semibold, color: caption)
        draw(date.formatted(format.day()), centerY: 44, size: 48, weight: .heavy, color: .white)
        draw(date.formatted(format.month(.wide)), centerY: 11, size: 12, weight: .semibold, color: caption)
    }

    private static func drawMoon(_ phase: MoonPhase) {
        let background = NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 88, height: 88), xRadius: 8, yRadius: 8)
        NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 1).setFill()
        background.fill()
        let center = CGPoint(x: 45, y: 51)
        let radius: CGFloat = 30
        let circle = NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius,
                                               width: radius * 2, height: radius * 2))
        NSColor(srgbRed: 0.16, green: 0.20, blue: 0.29, alpha: 1).setFill()
        circle.fill()
        NSColor(srgbRed: 0.32, green: 0.38, blue: 0.48, alpha: 1).setStroke()
        circle.stroke()

        if phase.illumination > 0 {
            let light = NSBezierPath()
            let side: CGFloat = phase.waxing ? 1 : -1
            let terminator = 1 - 2 * phase.illumination
            for step in 0...60 {
                let y = Double(step - 30)
                let edge = sqrt(max(0, radius * radius - y * y))
                let point = CGPoint(x: center.x + side * edge, y: center.y + y)
                if step == 0 { light.move(to: point) }
                else { light.line(to: point) }
            }
            for step in (0...60).reversed() {
                let y = Double(step - 30)
                let edge = sqrt(max(0, radius * radius - y * y))
                light.line(to: CGPoint(x: center.x + side * edge * terminator, y: center.y + y))
            }
            light.close()
            NSGraphicsContext.saveGraphicsState()
            light.addClip()
            NSGradient(starting: NSColor(srgbRed: 0.65, green: 0.70, blue: 0.77, alpha: 1),
                       ending: NSColor(srgbRed: 0.96, green: 0.94, blue: 0.86, alpha: 1))?
                .draw(in: circle.bounds, angle: 35)
            NSColor(srgbRed: 0.37, green: 0.42, blue: 0.50, alpha: 0.28).setFill()
            for (x, y, width, height) in [(27, 52, 15, 10), (39, 59, 17, 13), (50, 46, 13, 9),
                                          (33, 36, 9, 7), (55, 64, 6, 5), (57, 33, 6, 5)] {
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: width, height: height)).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        (phase.name as NSString).draw(in: NSRect(x: 1, y: 4, width: 88, height: 14),
                                      withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                                                       .foregroundColor: NSColor.white, .paragraphStyle: paragraph])
    }

    private static func drawWeather(_ weather: WeatherTile, rainfall: Bool) {
        let top = rainfall ? NSColor(srgbRed: 0.1, green: 0.34, blue: 0.55, alpha: 1)
                          : NSColor(srgbRed: 0.42, green: 0.22, blue: 0.32, alpha: 1)
        let bounds = NSRect(x: 1, y: 1, width: 88, height: 88)
        NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.09, blue: 0.17, alpha: 1), ending: top)?
            .draw(in: NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8), angle: 90)

        func text(_ value: String, x: CGFloat = 45, y: CGFloat, size: CGFloat, color: NSColor = .white) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
                .foregroundColor: color
            ]
            let string = value as NSString
            let measured = string.size(withAttributes: attributes)
            string.draw(at: CGPoint(x: x - measured.width / 2, y: y), withAttributes: attributes)
        }

        switch weather {
        case .message(let value):
            text(rainfall ? "RAINFALL" : "TEMPERATURE", y: 67, size: 9)
            text(value, y: 35, size: 9)
        case .temperature(let now, let low, let high):
            text("TEMP · °C", y: 72, size: 9)
            text(now, y: 28, size: 36)
            text(low, x: 23, y: 10, size: 14, color: .systemCyan)
            text(high, x: 67, y: 10, size: 14, color: .systemOrange)
            text("LOW", x: 23, y: 3, size: 7)
            text("HIGH", x: 67, y: 3, size: 7)
        case .rain(let wet, let timing, let phase):
            text(wet ? "RAIN NOW" : "DRY NOW", y: 70, size: 11)
            let symbol = wet ? "cloud.fill" : "cloud"
            let configuration = NSImage.SymbolConfiguration(pointSize: 32, weight: .medium)
                .applying(.init(paletteColors: [.white]))
            NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)?
                .draw(in: NSRect(x: 22, y: wet ? 39 : 29, width: 46, height: 28))
            if wet {
                NSColor.systemCyan.setStroke()
                for index in 0..<5 {
                    let x = 27 + CGFloat(index) * 8
                    let y = 24 + CGFloat((index + phase) % 3) * 3
                    let drop = NSBezierPath()
                    drop.lineWidth = 2
                    drop.lineCapStyle = .round
                    drop.move(to: CGPoint(x: x, y: y))
                    drop.line(to: CGPoint(x: x + 2, y: y + 6))
                    drop.stroke()
                }
            }
            text(timing, y: 7, size: 10)
        }
    }

    private static func drawClock(color: Int, date: Date) {
        let center = CGPoint(x: 45, y: 45)
        let face = NSBezierPath(roundedRect: CGRect(x: 1, y: 1, width: 88, height: 88), xRadius: 8, yRadius: 8)
        DeckColor.color(color).setFill()
        face.fill()

        func point(angle: Double, radius: Double) -> CGPoint {
            CGPoint(x: center.x + sin(angle) * radius, y: center.y + cos(angle) * radius)
        }

        func stroke(from: CGPoint, to: CGPoint, width: CGFloat, color: NSColor) {
            let path = NSBezierPath()
            path.move(to: from)
            path.line(to: to)
            path.lineWidth = width
            path.lineCapStyle = .round
            color.setStroke()
            path.stroke()
        }

        for hour in 0..<12 where hour % 3 != 0 {
            let angle = Double(hour) * .pi / 6
            let edge = 38 / max(abs(sin(angle)), abs(cos(angle)))
            stroke(from: point(angle: angle, radius: edge - 5), to: point(angle: angle, radius: edge),
                   width: 2, color: NSColor.white.withAlphaComponent(0.78))
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        for (number, x, y) in [("12", 45, 78), ("3", 78, 45), ("6", 45, 12), ("9", 12, 45)] {
            let text = number as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: Double(x) - size.width / 2, y: Double(y) - size.height / 2), withAttributes: attributes)
        }

        let time = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute, .second], from: date)
        let seconds = Double(time.second ?? 0)
        let minutes = Double(time.minute ?? 0) + seconds / 60
        let hours = Double((time.hour ?? 0) % 12) + minutes / 60
        stroke(from: center, to: point(angle: hours * .pi / 6, radius: 20), width: 5, color: .white)
        stroke(from: center, to: point(angle: minutes * .pi / 30, radius: 29), width: 3, color: .white)
        let angle = seconds * .pi / 30
        let accent = NSColor(srgbRed: 1, green: 0.73, blue: 0.38, alpha: 1)
        stroke(from: point(angle: angle, radius: -7), to: point(angle: angle, radius: 32), width: 1.5, color: accent)
        accent.setFill()
        NSBezierPath(ovalIn: CGRect(x: 42.5, y: 42.5, width: 5, height: 5)).fill()
    }

}

import AppKit
import CoreGraphics

enum TileFace: String, Codable {
    case clock, rainfall, temperature

    var isWeather: Bool { self == .rainfall || self == .temperature }
}

struct TileStyle: Codable, Hashable {
    var label = ""
    var symbol = ""
    var color = 0
    var face: TileFace?
}

enum DeckColor: Int, CaseIterable {
    case graphite, blue, green, purple, red, amber
    static let names = ["Graphite", "Blue", "Green", "Purple", "Red", "Amber"]
    static let values: [[UInt8]] = [[28, 34, 43], [22, 76, 143], [16, 106, 76], [96, 55, 144], [145, 42, 57], [135, 82, 19]]

    static func rgb(_ index: Int) -> [UInt8] { values[Self(rawValue: index)?.rawValue ?? 0] }

    static func color(_ index: Int) -> NSColor {
        let rgb = rgb(index)
        return NSColor(srgbRed: Double(rgb[0]) / 255, green: Double(rgb[1]) / 255, blue: Double(rgb[2]) / 255, alpha: 1)
    }
}

struct Shortcut: Codable {
    var code: UInt16
    var modifiers: UInt64
    var name: String
}

enum ActionKind: Int, Codable, CaseIterable {
    case none, shortcut, openApp, openURL, switchSet, nextSet
    static let names = ["None", "Keyboard shortcut", "Open application", "Open URL", "Switch to set", "Next set"]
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
}

struct ProfileLibrary: Codable {
    var sets: [DeckSet]
    var manual: UUID
    var followApps = true
    var weatherLocation: WeatherLocation?

    static func initial() -> Self {
        var first = DeckSet(name: "General")
        first.tiles[Control.tile(0).key] = TileStyle(label: "Finder", symbol: "folder", color: 1)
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
    static func render(_ style: TileStyle, appIcon: NSImage? = nil, weather: WeatherTile? = nil, at date: Date = .now) -> [UInt8] {
        let size = 90
        let blank = [UInt8](repeating: 0, count: size * size * 2)
        let label = String(style.label.prefix(40))
        let symbol = style.symbol.isEmpty ? nil : NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)
        guard weather != nil || appIcon != nil || style.face == .clock || !label.isEmpty || symbol != nil else { return blank }
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return blank }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        if let weather {
            drawWeather(weather, rainfall: style.face == .rainfall)
        } else if style.face == .clock && appIcon == nil {
            drawClock(color: style.color, date: date)
        } else {
            DeckColor.color(style.color).setFill()
            NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: 86, height: 86), xRadius: 12, yRadius: 12).fill()

            if let appIcon {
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
                let hasIcon = appIcon != nil || symbol != nil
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

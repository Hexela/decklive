import Foundation

struct MoonPhase: Equatable {
    private let step: Int

    init(at date: Date) {
        // Mean synodic month and the 2000-01-06 18:14 UTC new moon, NASA phase catalog.
        let cycles = (date.timeIntervalSince1970 - 947_182_440) / (29.530588 * 86_400)
        let fraction = cycles - floor(cycles)
        step = Int((fraction * 240).rounded()) % 240
    }

    var waxing: Bool { step < 120 }
    var illumination: Double { (1 - cos(Double(step) / 240 * 2 * .pi)) / 2 }

    var name: String {
        switch step {
        case 0...4, 236...239: "New moon"
        case 5...55: "Waxing crescent"
        case 56...64: "First quarter"
        case 65...115: "Waxing gibbous"
        case 116...124: "Full moon"
        case 125...175: "Waning gibbous"
        case 176...184: "Last quarter"
        default: "Waning crescent"
        }
    }
}

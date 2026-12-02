import Foundation

enum Control: Hashable, Sendable {
    case tile(Int), button(Int), dialPress(Int), dialLeft(Int), dialRight(Int)

    var key: String {
        switch self {
        case .tile(let i): "tile-\(i)"
        case .button(let i): "button-\(i)"
        case .dialPress(let i): "dial-\(i)-press"
        case .dialLeft(let i): "dial-\(i)-left"
        case .dialRight(let i): "dial-\(i)-right"
        }
    }

    var title: String {
        switch self {
        case .tile(let i): "Touch key \(i + 1)"
        case .button(let i): i == 0 ? "Home button" : "Button \(i)"
        case .dialPress(let i): (i == 0 ? "Upper" : "Lower") + " dial press"
        case .dialLeft(let i): (i == 0 ? "Upper" : "Lower") + " dial left"
        case .dialRight(let i): (i == 0 ? "Upper" : "Lower") + " dial right"
        }
    }
}

struct LiveSWire {
    static let maximumBrightness: UInt8 = 10
    static let display: [UInt8] = [0, 0x4d]
    static let buttons: [UInt8] = [7, 8, 9, 10]
    static let dials: [UInt8] = [1, 2]

    private var touches: Set<UInt8> = []
    private var held: Set<UInt8> = []

    mutating func input(_ packet: [UInt8]) -> (Control, Int)? {
        guard packet.count >= 3, packet[0] == packet.count, packet[2] == 0 else { return nil }
        switch packet[1] {
        case 0 where packet.count >= 5:
            let id = packet[3]
            guard packet[4] == 0 else { held.remove(id); return nil }
            guard held.insert(id).inserted else { return nil }
            if let index = Self.buttons.firstIndex(of: id) { return (.button(index), 1) }
            if let index = Self.dials.firstIndex(of: id) { return (.dialPress(index), 1) }
        case 1 where packet.count >= 5:
            guard let index = Self.dials.firstIndex(of: packet[3]) else { return nil }
            let delta = Int(Int8(bitPattern: packet[4]))
            if delta != 0 { return (delta < 0 ? .dialLeft(index) : .dialRight(index), abs(delta)) }
        case 0x4d where packet.count >= 9:
            guard touches.insert(packet[8]).inserted else { return nil }
            let x = Int(packet[4]) << 8 | Int(packet[5])
            let y = Int(packet[6]) << 8 | Int(packet[7])
            guard (15..<465).contains(x), y < 270 else { return nil }
            return (.tile(y / 90 * 5 + (x - 15) / 90), 1)
        case 0x6d where packet.count >= 9:
            touches.remove(packet[8])
        default: break
        }
        return nil
    }

    static func region(_ index: Int, pixels: [UInt8]) -> [UInt8] {
        let x = 15 + index % 5 * 90
        let y = index / 5 * 90
        return display + [UInt8(x >> 8), UInt8(truncatingIfNeeded: x), 0, UInt8(y), 0, 90, 0, 90] + pixels
    }

    static func frame(opcode: UInt8 = 2, payload: [UInt8]) -> [UInt8] {
        var header: [UInt8] = [0x80 | opcode]
        if payload.count < 126 {
            header.append(0x80 | UInt8(payload.count))
        } else {
            header += [0xfe, UInt8(payload.count >> 8), UInt8(truncatingIfNeeded: payload.count)]
        }
        let mask = (0..<4).map { _ in UInt8.random(in: .min ... .max) }
        var bytes = header + mask
        bytes.reserveCapacity(bytes.count + payload.count)
        for i in payload.indices { bytes.append(payload[i] ^ mask[i & 3]) }
        return bytes
    }
}

struct FrameReader {
    private var buffer: [UInt8] = []

    mutating func append(_ bytes: ArraySlice<UInt8>) { buffer += bytes }

    mutating func next() -> (UInt8, [UInt8])? {
        while buffer.count >= 2 {
            let opcode = buffer[0]
            // Device messages are complete, unmasked binary or control frames.
            guard [0x82, 0x88, 0x89, 0x8a].contains(opcode), buffer[1] < 128 else {
                buffer.removeFirst()
                continue
            }
            var length = Int(buffer[1])
            var header = 2
            if length == 126 {
                guard buffer.count >= 4 else { return nil }
                length = Int(buffer[2]) << 8 | Int(buffer[3])
                header = 4
            }
            guard length <= 4096 else { buffer.removeFirst(); continue }
            guard buffer.count >= header + length else { return nil }
            let payload = Array(buffer[header..<(header + length)])
            buffer.removeFirst(header + length)
            return (opcode, payload)
        }
        return nil
    }
}

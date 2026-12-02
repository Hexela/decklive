import Darwin
import Dispatch
import Foundation
import IOKit
import IOKit.serial

struct DeckAppearance: Equatable, Sendable {
    var tiles: [[UInt8]]
    var lights: [[UInt8]]
    var brightness: UInt8 = LiveSWire.maximumBrightness

    static let blackout = Self(
        tiles: Array(repeating: Array(repeating: 0, count: 90 * 90 * 2), count: 15),
        lights: Array(repeating: [0, 0, 0], count: 4),
        brightness: 0
    )
}

enum DriverEvent: Sendable {
    case status(String, Bool), input(Control, Int, UInt64)
}

actor LiveSDriver {
    private let queue = DispatchSerialQueue(label: "DeckLive.Serial", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let deliver: @Sendable (DriverEvent) -> Void
    private let testPort: String?
    private var fd: Int32 = -1
    private var reader: DispatchSourceRead?
    private var retry: DispatchWorkItem?
    private var deadline: DispatchWorkItem?
    private var ready = false
    private var handshake: [UInt8] = []
    private var frames = FrameReader()
    private var wire = LiveSWire()
    private var desired: DeckAppearance?
    private var revision: UInt64 = 0
    private var completedRevision: UInt64 = 0
    private var writingRevision: UInt64 = 0
    private var applied: DeckAppearance?
    private var writing: DeckAppearance?
    private var commands: ArraySlice<(UInt8, [UInt8])> = []
    private var transaction: UInt8 = 0
    private var awaiting: UInt8?
    private var status = ""

    init(testPort: String? = nil, deliver: @escaping @Sendable (DriverEvent) -> Void) {
        self.testPort = testPort
        self.deliver = deliver
    }

    func connect() {
        retry?.cancel()
        retry = nil
        guard fd == -1 else { return }
        guard let port = testPort ?? Self.findPort() else {
            reconnect("Connect a Loupedeck Live S")
            return
        }
        guard testPort != nil || !Self.inUse(port) else {
            reconnect("Device in use. Quit the Logitech background service, then retry.")
            return
        }
        fd = open(port, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { reconnect("Cannot open the Live S serial port"); return }

        var settings = termios()
        guard ioctl(fd, TIOCEXCL) == 0, tcgetattr(fd, &settings) == 0 else {
            reconnect("Cannot claim the Live S serial port")
            return
        }
        cfmakeraw(&settings)
        settings.c_cflag |= UInt(CLOCAL | CREAD)
        guard tcsetattr(fd, TCSANOW, &settings) == 0 else {
            reconnect("Cannot configure the Live S serial port")
            return
        }
        // IOSSIOSPEED configures the device's nonstandard 256000 baud rate on macOS.
        var baud: speed_t = 256_000
        if testPort == nil, ioctl(fd, 0x80085402, &baud) != 0 {
            reconnect("Cannot configure the Live S baud rate")
            return
        }
        _ = tcflush(fd, TCIOFLUSH)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let portDescriptor = fd
        source.setCancelHandler { close(portDescriptor) }
        source.setEventHandler { [weak self] in self?.assumeIsolated { $0.readAvailable() } }
        reader = source
        source.resume()
        setStatus("Connecting to Live S…")
        let request = "GET /index.html HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
        if writeAll(Array(request.utf8)) { armDeadline("Live S did not respond to the serial handshake") }
    }

    func show(_ appearance: DeckAppearance, revision: UInt64) {
        guard revision >= self.revision else { return }
        self.revision = revision
        desired = appearance
        beginUpdate()
    }

    private static func findPort() -> String? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            func property(_ name: String) -> Any? {
                IORegistryEntrySearchCFProperty(service, kIOServicePlane, name as CFString, kCFAllocatorDefault, options)
            }
            if property("idVendor") as? Int == 0x2ec2, property("idProduct") as? Int == 6,
               let port = property(kIOCalloutDeviceKey) as? String {
                return port
            }
        }
        return nil
    }

    private static func inUse(_ port: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-t", "--", port]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private func setStatus(_ value: String) {
        guard status != value else { return }
        status = value
        deliver(.status(value, ready))
    }

    func disconnect() {
        if ready {
            _ = writeAll(LiveSWire.frame(opcode: 8, payload: []))
        }
        retry?.cancel()
        retry = nil
        closePort()
    }

    private func closePort() {
        deadline?.cancel()
        deadline = nil
        if let reader { reader.cancel() }
        else if fd >= 0 { close(fd) }
        reader = nil
        fd = -1
        ready = false
        handshake = []
        frames = FrameReader()
        wire = LiveSWire()
        applied = nil
        writing = nil
        commands = []
        awaiting = nil
    }

    private func reconnect(_ message: String) {
        closePort()
        setStatus(message)
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.assumeIsolated { $0.connect() } }
        retry = work
        queue.asyncAfter(deadline: .now() + .seconds(5), execute: work)
    }

    private func armDeadline(_ message: String) {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.assumeIsolated { $0.reconnect(message) } }
        deadline = work
        queue.asyncAfter(deadline: .now() + .seconds(2), execute: work)
    }

    private func readAvailable() {
        guard fd >= 0 else { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(fd, &bytes, bytes.count)
        if count < 0 && [EAGAIN, EINTR].contains(errno) { return }
        guard count > 0 else { reconnect("Live S disconnected"); return }
        if ready {
            frames.append(bytes.prefix(count))
        } else {
            handshake += bytes.prefix(count)
            let response = Data(handshake)
            let separator = response.range(of: Data([13, 10, 13, 10])) ?? response.range(of: Data([10, 10]))
            guard let separator else {
                if handshake.count > 4096 { reconnect("Invalid Live S handshake") }
                return
            }
            guard String(decoding: response[..<separator.lowerBound], as: UTF8.self).hasPrefix("HTTP/1.1 101") else {
                reconnect("Live S rejected the handshake")
                return
            }
            frames.append(handshake[separator.upperBound...])
            handshake = []
            deadline?.cancel()
            ready = true
            setStatus("Live S connected")
            beginUpdate()
        }
        while ready, let (opcode, packet) = frames.next() {
            switch opcode {
            case 0x88: reconnect("Live S closed the connection")
            case 0x89: _ = writeAll(LiveSWire.frame(opcode: 10, payload: packet))
            case 0x82:
                if packet.count >= 3, let awaiting, packet[2] == awaiting {
                    deadline?.cancel()
                    self.awaiting = nil
                    sendNext()
                } else if let (control, repeatCount) = wire.input(packet) {
                    // Keep the displayed set and its actions in sync during set changes.
                    if completedRevision == revision { deliver(.input(control, repeatCount, completedRevision)) }
                }
            default: break
            }
        }
    }

    private func beginUpdate() {
        guard ready, writing == nil, let desired else { return }
        guard desired != applied else { completedRevision = revision; return }
        writingRevision = revision
        writing = desired
        var update: [(UInt8, [UInt8])] = []
        let brightnessChanged = desired.brightness != applied?.brightness
        if brightnessChanged && desired.brightness == 0 {
            update.append((0x09, [0]))
        }
        for index in desired.lights.indices where desired.lights[index] != applied?.lights[index] {
            update.append((0x02, [LiveSWire.buttons[index]] + desired.lights[index]))
        }
        var hasNewPixels = false
        for index in desired.tiles.indices where desired.tiles[index] != applied?.tiles[index] {
            update.append((0x10, LiveSWire.region(index, pixels: desired.tiles[index])))
            hasNewPixels = true
        }
        if hasNewPixels { update.append((0x0f, LiveSWire.display)) }
        if brightnessChanged && desired.brightness > 0 {
            update.append((0x09, [desired.brightness]))
        }
        commands = update[...]
        sendNext()
    }

    private func sendNext() {
        guard let (command, payload) = commands.popFirst() else {
            applied = writing
            completedRevision = writingRevision
            writing = nil
            beginUpdate()
            return
        }
        transaction = transaction == 255 ? 1 : transaction + 1
        awaiting = transaction
        let packet = [UInt8(clamping: payload.count + 3), command, transaction] + payload
        if writeAll(LiveSWire.frame(payload: packet)) { armDeadline("Live S stopped responding during an update") }
    }

    private func writeAll(_ bytes: [UInt8]) -> Bool {
        let stop = DispatchTime.now() + .seconds(2)
        let success = bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count, DispatchTime.now() < stop {
                let count = Darwin.write(fd, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
                if count > 0 { offset += count; continue }
                if count < 0 && errno == EINTR { continue }
                guard count < 0, errno == EAGAIN else { return false }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&descriptor, 1, 100) >= 0 || errno == EINTR else { return false }
            }
            return offset == buffer.count
        }
        if !success { reconnect("Live S serial write failed") }
        return success
    }
}

import AudioToolbox
import CoreAudio

enum SystemVolume {
    static func adjust(by steps: Int) -> Bool {
        guard let device = defaultOutputDevice() else { return false }
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar] {
            var address = outputProperty(selector)
            var volume: Float32 = 0
            guard read(device, address: &address, value: &volume) else { continue }
            let target = min(1, max(0, volume + Float32(steps) / 16))
            if write(device, address: &address, value: target) { return true }
        }
        return false
    }

    static func toggleMute() -> Bool {
        guard let device = defaultOutputDevice() else { return false }
        var address = outputProperty(kAudioDevicePropertyMute)
        var muted: UInt32 = 0
        guard read(device, address: &address, value: &muted) else { return false }
        return write(device, address: &address, value: UInt32(muted == 0 ? 1 : 0))
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        guard read(AudioObjectID(kAudioObjectSystemObject), address: &address, value: &device),
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func outputProperty(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T>(_ device: AudioObjectID, address: inout AudioObjectPropertyAddress, value: inout T) -> Bool {
        withUnsafeMutableBytes(of: &value) { bytes in
            guard let pointer = bytes.baseAddress else { return false }
            var size = UInt32(bytes.count)
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer) == noErr
                && size == UInt32(bytes.count)
        }
    }

    private static func write<T>(_ device: AudioObjectID, address: inout AudioObjectPropertyAddress, value: T) -> Bool {
        withUnsafeBytes(of: value) { bytes in
            guard let pointer = bytes.baseAddress else { return false }
            return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(bytes.count), pointer) == noErr
        }
    }
}

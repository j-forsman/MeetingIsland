import CoreAudio

/// Whether some app is using the microphone, most likely for a call. Core Audio
/// tells which processes have input running without microphone permission, since
/// nothing is recorded here. Asked per process, not per device: a headset that
/// is both microphone and speaker counts as running for plain playback too.
enum Microphone {
    static var isInUse: Bool {
        processes.contains { process in
            var address = address(kAudioProcessPropertyIsRunningInput)
            var running: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
        }
    }

    /// Every process Core Audio knows of; empty if it can't be asked.
    static var processes: [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}

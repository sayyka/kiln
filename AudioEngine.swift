import AudioToolbox
import CoreAudio
import Foundation

/// Small helpers around Core Audio's property calls.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var a = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func double(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
        var a = address(selector), value: Double = 0, size = UInt32(MemoryLayout<Double>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let value = value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func defaultOutput() -> AudioObjectID? {
        guard let id = uint32(system, kAudioHardwarePropertyDefaultOutputDevice), id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func thisProcess() -> AudioObjectID? {
        var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid(), id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    /// True if any other app is playing sound right now.
    static func othersPlaying() -> Bool {
        var a = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return false }
        let me = thisProcess()
        return ids.contains { $0 != me && $0 != 0 && uint32($0, kAudioProcessPropertyIsRunningOutput) == 1 }
    }

    // The same volume that the Mac's volume keys change.
    private static var volumeAddress: AudioObjectPropertyAddress {
        address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    }

    static func volume(_ id: AudioObjectID) -> Float? {
        var a = volumeAddress, value: Float32 = 0, size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectHasProperty(id, &a) else { return nil }
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func setVolume(_ id: AudioObjectID, _ volume: Float) {
        var a = volumeAddress, value = Float32(min(max(volume, 0), 1))
        _ = AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    /// Calls back on the main queue when a property changes. Returns a closure that stops listening.
    static func observe(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress, _ change: @escaping () -> Void) -> () -> Void {
        var a = address
        let block: AudioObjectPropertyListenerBlock = { _, _ in change() }
        AudioObjectAddPropertyListenerBlock(id, &a, DispatchQueue.main, block)
        return {
            var a = address
            AudioObjectRemovePropertyListenerBlock(id, &a, DispatchQueue.main, block)
        }
    }

    static func observeVolume(_ id: AudioObjectID, _ change: @escaping () -> Void) -> () -> Void {
        observe(id, volumeAddress, change)
    }
}

struct EngineError: Error {
    let step: String
    let status: OSStatus
}

/// Takes everything the Mac is playing, runs it through KilnCore and plays it on the speaker.
/// Uses Apple's process taps, so no audio driver is installed. If the app quits, normal sound returns.
final class AudioEngine {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private(set) var core: OpaquePointer?

    var isRunning: Bool { core != nil }

    func start(device: AudioObjectID, bands: [Float], bass: Float, treble: Float) throws {
        stop()
        do {
            guard let uid = HAL.string(device, kAudioDevicePropertyDeviceUID) else { throw EngineError(step: "speaker", status: -1) }
            // Leaving this app out of the capture is what prevents a feedback loop, so never continue without it.
            guard let me = HAL.thisProcess() else { throw EngineError(step: "process", status: -1) }

            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
            description.name = "Kiln"
            description.isPrivate = true
            description.muteBehavior = .mutedWhenTapped
            try check("tap", AudioHardwareCreateProcessTap(description, &tap))

            let settings: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Kiln",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]]
            ]
            try check("device", AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate))

            let rate = HAL.double(aggregate, kAudioDevicePropertyNominalSampleRate)
                ?? HAL.double(device, kAudioDevicePropertyNominalSampleRate) ?? 48000
            guard let core = kiln_create(rate) else { throw EngineError(step: "memory", status: -1) }
            self.core = core
            kiln_set(core, bands, bass, treble)
            try check("start", kiln_start(core, aggregate))
        } catch {
            stop()
            throw error
        }
    }

    func update(bands: [Float], bass: Float, treble: Float) {
        if let core = core { kiln_set(core, bands, bass, treble) }
    }

    func stop() {
        if let core = core { kiln_stop(core) }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        if let core = core { kiln_destroy(core) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        core = nil
    }

    private func check(_ step: String, _ status: OSStatus) throws {
        if status != noErr { throw EngineError(step: step, status: status) }
    }
}

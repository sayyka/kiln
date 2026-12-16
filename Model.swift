import AppKit
import Combine
import CoreAudio
import ServiceManagement

struct Preset: Equatable {
    let name: String
    let bass: Float
    let treble: Float
    let bands: [Float] // dB at 60, 110, 200, 380, 700, 1.3k, 2.5k, 4.7k, 8.8k, 16k Hz

    // Starting points, meant to be tuned by ear.
    static let all = [
        Preset(name: "Flat", bass: 0, treble: 0, bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Music", bass: 2, treble: 2, bands: [0, 0, -1.5, -2, -0.5, 0, 0.5, 0, 0, 0.5]),
        Preset(name: "Movies", bass: 3, treble: 0, bands: [0, -0.5, -2, -1.5, 0.5, 2, 3, 1.5, 0.5, 0]),
        Preset(name: "Night", bass: -5, treble: -3, bands: [-6, -4, -2, 0, 1.5, 2.5, 3, 2, 1, 0]),
        Preset(name: "Vocals", bass: -3, treble: 0, bands: [-4, -2.5, -2, -0.5, 1.5, 3, 3.5, 2, 0, -0.5])
    ]
    static let mine = "Mine"
}

final class Model: ObservableObject {
    static let range: ClosedRange<Float> = -12...12

    @Published private(set) var isOn: Bool
    @Published private(set) var bands: [Float]
    @Published private(set) var bass: Float
    @Published private(set) var treble: Float
    @Published private(set) var preset: String
    @Published private(set) var volume: Float?
    @Published private(set) var deviceName = ""
    @Published private(set) var running = false
    @Published private(set) var matches = false
    @Published private(set) var problem: String?
    @Published private(set) var limiting = false
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Published var activeBand: Int?

    private let store = UserDefaults.standard
    private let engine = AudioEngine()
    private var device: AudioObjectID?
    private var deviceUID = ""
    private var stopObserving: [() -> Void] = []
    private var pending: DispatchWorkItem?
    private var timer: Timer?
    private var startedAt = Date()
    private var quietChecks = 0

    init() {
        isOn = store.object(forKey: "on") as? Bool ?? true
        let savedBands = (store.array(forKey: "bands") as? [Double])?.map { Float($0) }
        let name = store.string(forKey: "preset")
        if name == Preset.mine, let saved = savedBands, saved.count == 10 {
            bands = saved
            bass = store.float(forKey: "bass")
            treble = store.float(forKey: "treble")
            preset = Preset.mine
        } else {
            let p = Preset.all.first { $0.name == name } ?? Preset.all[1]
            bands = p.bands
            bass = p.bass
            treble = p.treble
            preset = p.name
        }

        _ = HAL.observe(HAL.system, HAL.address(kAudioHardwarePropertyDefaultOutputDevice)) { [weak self] in
            guard let self = self, HAL.defaultOutput() != self.device else { return }
            self.refreshSoon()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in self?.refreshSoon()
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    // MARK: Settings

    func setOn(_ on: Bool) {
        isOn = on
        store.set(on, forKey: "on")
        refresh()
    }

    func setBand(_ i: Int, _ db: Float) {
        var value = min(max(db, Model.range.lowerBound), Model.range.upperBound)
        value = abs(value) < 0.6 ? 0 : (value * 2).rounded() / 2 // settles on zero and half steps
        guard bands[i] != value else { return }
        bands[i] = value
        edited()
    }

    func setBass(_ db: Float) {
        let value = abs(db) < 0.4 ? 0 : (db * 2).rounded() / 2
        guard bass != value else { return }
        bass = value
        edited()
    }

    func setTreble(_ db: Float) {
        let value = abs(db) < 0.4 ? 0 : (db * 2).rounded() / 2
        guard treble != value else { return }
        treble = value
        edited()
    }

    private func edited() {
        preset = Preset.mine
        store.set(bands.map { Double($0) }, forKey: "mineBands")
        store.set(bass, forKey: "mineBass")
        store.set(treble, forKey: "mineTreble")
        apply()
    }

    var hasMine: Bool { preset == Preset.mine || store.array(forKey: "mineBands") != nil }

    func choose(_ name: String) {
        if name == Preset.mine {
            guard let saved = store.array(forKey: "mineBands") as? [Double], saved.count == 10 else { return }
            bands = saved.map { Float($0) }
            bass = store.float(forKey: "mineBass")
            treble = store.float(forKey: "mineTreble")
        } else if let p = Preset.all.first(where: { $0.name == name }) {
            bands = p.bands
            bass = p.bass
            treble = p.treble
        }
        preset = name
        apply()
    }

    private func apply() {
        store.set(bands.map { Double($0) }, forKey: "bands")
        store.set(bass, forKey: "bass")
        store.set(treble, forKey: "treble")
        store.set(preset, forKey: "preset")
        engine.update(bands: bands, bass: bass, treble: treble)
    }

    func setVolume(_ v: Float) {
        guard let device = device, volume != nil else { return }
        volume = v
        HAL.setVolume(device, v)
    }

    /// Makes the current output the speaker that Kiln works with.
    func useThisSpeaker() {
        store.set(deviceUID, forKey: "speaker")
        refresh()
    }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Kiln: open at login failed: \(error.localizedDescription)")
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func quit() {
        engine.stop()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    func shutDown() { engine.stop() }

    // MARK: Speaker

    // Bluetooth speakers announce themselves in several steps. Wait until they settle.
    private func refreshSoon() {
        engine.stop()
        running = false
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private func refresh() {
        engine.stop()
        running = false
        problem = nil
        stopObserving.forEach { $0() }
        stopObserving = []

        guard let id = HAL.defaultOutput() else {
            device = nil; deviceName = "No speaker"; deviceUID = ""; volume = nil; matches = false
            return
        }
        device = id
        deviceName = HAL.string(id, kAudioObjectPropertyName) ?? "Speaker"
        deviceUID = HAL.string(id, kAudioDevicePropertyDeviceUID) ?? ""
        volume = HAL.volume(id)
        if let chosen = store.string(forKey: "speaker") {
            matches = chosen == deviceUID
        } else {
            matches = deviceName.localizedCaseInsensitiveContains("kilburn")
            if matches { store.set(deviceUID, forKey: "speaker") }
        }
        if volume != nil {
            stopObserving.append(HAL.observeVolume(id) { [weak self] in self?.volume = HAL.volume(id) })
        }
        let rate = HAL.double(id, kAudioDevicePropertyNominalSampleRate)
        stopObserving.append(HAL.observe(id, HAL.address(kAudioDevicePropertyNominalSampleRate)) { [weak self] in
            if HAL.double(id, kAudioDevicePropertyNominalSampleRate) != rate { self?.refreshSoon() }
        })

        guard isOn, matches else { return }
        do {
            try engine.start(device: id, bands: bands, bass: bass, treble: treble)
            running = true
            startedAt = Date()
            quietChecks = 0
        } catch let error as EngineError {
            problem = "Couldn't start (\(error.step) \(error.status)). Turn Kiln off and on."
        } catch {
            problem = "Couldn't start. Turn Kiln off and on."
        }
    }

    private func tick() {
        guard let core = engine.core else {
            if limiting { limiting = false }
            return
        }
        let now = kiln_take_limiting(core)
        if now != limiting { limiting = now }

        // Without permission macOS doesn't report an error, it just sends silence.
        if kiln_heard_sound(core) {
            if problem != nil { problem = nil }
        } else if problem == nil, Date().timeIntervalSince(startedAt) > 3 {
            quietChecks = HAL.othersPlaying() ? quietChecks + 1 : 0
            if quietChecks > 12 { problem = "No sound reaching Kiln. Allow it in Privacy settings." }
        }
    }
}

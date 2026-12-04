import AppKit
import Observation
import TokenglassCore

/// The optional engine sound: a recording of an engine that revs with your token use.
/// Settings, the "Engine Sound" submenu, and the loop that ties the log watcher, the gauge,
/// the player and the menu bar tachometer together. Runs only while the sound or the gauge is on.
@MainActor
final class EngineSound: NSObject {
    static let shared = EngineSound()

    private enum Key {
        static let on = "engineSound", volume = "engineVolume"
        static let start = "engineRecordingStart", end = "engineRecordingEnd"
        static let gauge = "engineGauge"
    }

    private let defaults = UserDefaults.standard

    /// Turning it on without a recording does nothing; see `StatusController.toggleEngineSound`.
    var on: Bool {
        get { defaults.bool(forKey: Key.on) }
        set {
            defaults.set(newValue, forKey: Key.on)
            idle = EngineIdle()
            refresh()
        }
    }
    var volume: Double {
        get { defaults.object(forKey: Key.volume) as? Double ?? 0.5 }
        set { defaults.set(min(1, max(0, newValue)), forKey: Key.volume) }
    }
    /// The tachometer in the menu bar icon; works with the sound off too.
    var showGauge: Bool {
        get { defaults.bool(forKey: Key.gauge) }
        set {
            defaults.set(newValue, forKey: Key.gauge)
            refresh()
        }
    }

    // MARK: Recording

    /// Where the chosen recording is kept: a copy, so the original can move or go.
    private var recordingFolder: URL { Reader.storeURL.deletingLastPathComponent() }

    var recordingFile: URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: recordingFolder, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.lastPathComponent.hasPrefix("engine-recording.") }
    }

    /// The looped part of the recording, in seconds; nil for all of it.
    private var recordingRange: ClosedRange<Double>? {
        guard let a = defaults.object(forKey: Key.start) as? Double, let b = defaults.object(forKey: Key.end) as? Double, b > a else { return nil }
        return a...b
    }

    /// Copies an audio or video file in as the recording, looped whole.
    func chooseRecording(_ url: URL) throws {
        _ = try EngineRecording(contentsOf: url)  // refuse what can't be played before replacing anything
        if let old = recordingFile { try FileManager.default.removeItem(at: old) }
        try FileManager.default.createDirectory(at: recordingFolder, withIntermediateDirectories: true)
        let ext = url.pathExtension.isEmpty ? "audio" : url.pathExtension
        try FileManager.default.copyItem(at: url, to: recordingFolder.appending(path: "engine-recording." + ext))
        defaults.removeObject(forKey: Key.start)
        defaults.removeObject(forKey: Key.end)
        stopPlayer()
        refresh()
    }

    // MARK: Running

    /// The tachometer for the menu bar icon; nil while the gauge is hidden.
    @MainActor @Observable
    final class Display {
        fileprivate(set) var dial: EngineDial?
    }
    let display = Display()

    private var player: EnginePlayer?
    private var watcher: EngineWatcher?
    private var loop: Task<Void, Never>?
    private var gauge = EngineGauge()
    private var idle = EngineIdle()

    /// At launch: starts whatever was left on.
    func resume() { refresh() }

    /// Runs the watcher while the sound or the gauge needs it, and the player only for the sound.
    private func refresh() {
        let sound = on && recordingFile != nil
        if sound || showGauge { startEngine() } else { stopEngine() }
        // While it's switched off for idling, only tokens wake it.
        if sound, !idle.asleep { startPlayer() } else if !sound { stopPlayer() }
        if !showGauge { display.dial = nil }
    }

    private func startEngine() {
        guard loop == nil else { return }
        gauge = EngineGauge()
        var roots = [LogScanner.defaultRoot]
        if let extra = defaults.string(forKey: Reader.extraRootKey) { roots.append(URL(filePath: extra)) }
        let watcher = EngineWatcher(roots: roots) { records in
            Task { @MainActor in EngineSound.shared.feed(records) }
        }
        self.watcher = watcher
        watcher.start()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private func stopEngine() {
        loop?.cancel()
        loop = nil
        watcher?.stop()
        watcher = nil
        display.dial = nil
    }

    private func startPlayer() {
        guard player == nil, let file = recordingFile else { return }
        let player: EnginePlayer
        do {
            var recording = try EngineRecording(contentsOf: file)
            recording.range = recordingRange
            player = EnginePlayer(recording: recording)
        } catch {
            NSLog("Engine recording couldn't be read: \(error)")
            return
        }
        guard player.start() else { return }
        self.player = player
        idle = EngineIdle()
        // A little blip on the ignition so turning it on is audible.
        gauge.add(tokens: 1500)
    }

    private func stopPlayer() {
        player?.stop()
        player = nil
    }

    private func feed(_ records: [UsageRecord]) {
        for r in records { gauge.add(r.tokens) }
    }

    private func tick() {
        let rpm = gauge.tick(at: Date())
        if on {
            // Gone quiet: fade out, then let go of the audio device until tokens flow again.
            let (gain, woke) = idle.update(busy: EngineIdle.busy(gauge), at: Date())
            if woke { startPlayer() } else if idle.asleep { stopPlayer() }
            player?.set(.init(rpm: rpm, volume: volume * gain))
        }
        guard showGauge else { return }
        let dial = EngineDial(rpm: player?.heardRPM ?? rpm)
        if dial != display.dial { display.dial = dial }
    }

    // MARK: Menu

    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Engine Sound", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        fill(sub)
        item.submenu = sub
        return item
    }

    /// For the Menu Bar submenu.
    func gaugeItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Engine Gauge", action: #selector(StatusController.toggleEngineGauge), keyEquivalent: "")
        item.state = showGauge ? .on : .off
        return item
    }

    private func fill(_ sub: NSMenu) {
        sub.removeAllItems()
        sub.autoenablesItems = false
        let toggle = NSMenuItem(title: "On", action: #selector(StatusController.toggleEngineSound), keyEquivalent: "")
        toggle.state = on && recordingFile != nil ? .on : .off
        sub.addItem(toggle)
        sub.addItem(.separator())
        let label = NSMenuItem(title: "Volume", action: nil, keyEquivalent: "")
        label.isEnabled = false
        sub.addItem(label)
        let slider = NSSlider(value: volume, minValue: 0, maxValue: 1, target: self, action: #selector(volumeChanged(_:)))
        slider.isContinuous = true
        slider.isEnabled = on
        slider.frame = NSRect(x: 20, y: 4, width: 160, height: 22)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
        holder.addSubview(slider)
        let volumeItem = NSMenuItem()
        volumeItem.view = holder
        sub.addItem(volumeItem)
    }

    @objc private func volumeChanged(_ slider: NSSlider) { volume = slider.doubleValue }
}

extension StatusController {
    /// Turning it on the first time asks for a recording.
    @objc func toggleEngineSound() {
        let sound = EngineSound.shared
        if sound.on {
            sound.on = false
        } else if sound.recordingFile != nil || pickEngineRecording() {
            sound.on = true
        }
    }

    @objc func toggleEngineGauge() { EngineSound.shared.showGauge.toggle() }

    /// True if a recording was chosen and copied in.
    private func pickEngineRecording() -> Bool {
        close()
        NSApp.activate()
        let open = NSOpenPanel()
        open.allowedContentTypes = [.audio, .movie]
        open.message = "Choose a recording of an engine. It's looped, and plays faster and louder as your token use climbs."
        guard open.runModal() == .OK, let url = open.url else { return false }
        do {
            try EngineSound.shared.chooseRecording(url)
            return true
        } catch {
            SettingsMenu.alert("Couldn't use this recording", error.localizedDescription)
            return false
        }
    }
}

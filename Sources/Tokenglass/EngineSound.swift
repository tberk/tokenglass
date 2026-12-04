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
        static let gauge = "engineGauge"
    }

    private let defaults = UserDefaults.standard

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

    /// The engine recording shipped in the app, decoded once on first use.
    private lazy var recording: EngineRecording? = {
        guard let url = Bundle.main.url(forResource: "engine", withExtension: "m4a") else {
            NSLog("Engine recording is missing from the app bundle")
            return nil
        }
        do {
            return try EngineRecording(contentsOf: url)
        } catch {
            NSLog("Engine recording couldn't be read: \(error)")
            return nil
        }
    }()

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
        let sound = on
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
        guard player == nil, let recording else { return }
        let player = EnginePlayer(recording: recording)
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
        toggle.state = on ? .on : .off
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
    @objc func toggleEngineSound() { EngineSound.shared.on.toggle() }

    @objc func toggleEngineGauge() { EngineSound.shared.showGauge.toggle() }
}

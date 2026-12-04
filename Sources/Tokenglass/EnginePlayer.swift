import AVFoundation
import Synchronization
import TokenglassCore

/// An engine recording: its audio, mixed down to mono.
struct EngineRecording: Sendable {
    var samples: [Float]
    var sampleRate: Double
    /// The part to loop, in seconds; nil for all of it.
    var range: ClosedRange<Double>?

    init(samples: [Float], sampleRate: Double, range: ClosedRange<Double>? = nil) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.range = range
    }

    /// Reads any audio or video file AVFoundation can decode.
    init(contentsOf url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        let n = Int(buffer.frameLength), channels = Int(format.channelCount)
        var mono = [Float](repeating: 0, count: n)
        for c in 0..<channels {
            for i in 0..<n { mono[i] += data[c][i] / Float(channels) }
        }
        self.init(samples: mono, sampleRate: format.sampleRate)
    }
}

/// Plays an `EngineSampler` through AVAudioEngine. The main actor sets the controls; the audio
/// thread reads them through atomics, so it never takes a lock.
@MainActor
final class EnginePlayer {
    /// Shared with the render block. `sampler` is touched only on the audio thread.
    private final class Shared: @unchecked Sendable {
        var sampler: EngineSampler
        let rpm = Atomic<UInt64>(800.0.bitPattern)
        let volume = Atomic<UInt64>(0.5.bitPattern)
        /// Written back by the audio thread: the revs as heard right now.
        let heard = Atomic<UInt64>(800.0.bitPattern)

        init(sampler: EngineSampler) { self.sampler = sampler }

        func render(_ frames: Int, _ list: UnsafeMutablePointer<AudioBufferList>) {
            func get(_ a: borrowing Atomic<UInt64>) -> Double { Double(bitPattern: a.load(ordering: .relaxed)) }
            sampler.target = .init(rpm: get(rpm), volume: get(volume))
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard let first = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
            sampler.render(into: first, count: frames)
            heard.store(sampler.current.rpm.bitPattern, ordering: .relaxed)
            for b in buffers.dropFirst() {
                b.mData?.assumingMemoryBound(to: Float.self).update(from: first, count: frames)
            }
        }
    }

    private let recording: EngineRecording
    private var engine: AVAudioEngine?
    private var shared: Shared?
    private var observer: (any NSObjectProtocol)?
    private var controls = EngineSampler.Controls()

    init(recording: EngineRecording) { self.recording = recording }

    /// False if there's no audio output or the recording is too short to loop.
    @discardableResult
    func start() -> Bool {
        guard engine == nil else { return true }
        let engine = AVAudioEngine()
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let sampleRate = rate > 0 ? rate : 44100
        guard let sampler = EngineSampler(samples: recording.samples, sourceRate: recording.sampleRate,
                                          range: recording.range, sampleRate: sampleRate),
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return false }
        let shared = Shared(sampler: sampler)
        let node = Self.sourceNode(format: format, shared: shared)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            NSLog("Engine sound couldn't start: \(error)")
            return false
        }
        self.engine = engine
        self.shared = shared
        // Whatever was set before (or before a restart) carries over.
        set(controls)
        // Output device changed (headphones, AirPods): the engine stops; rebuild it.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.engine != nil else { return }
                self.stop()
                self.start()
            }
        }
        return true
    }

    /// Nonisolated on purpose: a closure made inside a main-actor method inherits that isolation,
    /// and Swift 6 traps when Core Audio calls it on the audio thread.
    private nonisolated static func sourceNode(format: AVAudioFormat, shared: Shared) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frames, list in
            shared.render(Int(frames), list)
            return noErr
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        engine = nil
        shared = nil
    }

    func set(_ c: EngineSampler.Controls) {
        controls = c
        guard let shared else { return }
        shared.rpm.store(c.rpm.bitPattern, ordering: .relaxed)
        shared.volume.store(c.volume.bitPattern, ordering: .relaxed)
    }

    /// The revs as last rendered (smoothed); nil when not playing.
    var heardRPM: Double? { shared.map { Double(bitPattern: $0.heard.load(ordering: .relaxed)) } }
}

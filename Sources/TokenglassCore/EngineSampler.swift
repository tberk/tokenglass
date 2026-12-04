import Foundation

/// Plays a recorded engine on a loop, driven by the revs.
///
/// The recording is taken as the engine at full song (for a limiter clip, the limiter).
/// Lower revs play it slower, which lowers pitch and stretches the stutter, and quieter;
/// at the redline it plays at its own speed and full volume. The loop's seam is crossfaded.
public struct EngineSampler: Sendable {
    public struct Controls: Sendable, Equatable {
        /// 800 (idle) ... 7000 (redline).
        public var rpm = 800.0
        /// 0...1: master volume.
        public var volume = 0.5

        public init(rpm: Double = 800, volume: Double = 0.5) {
            self.rpm = rpm
            self.volume = volume
        }
    }

    /// Playback speed at idle and at the redline, relative to the recording.
    public static let idleSpeed = 0.6, fullSpeed = 1.0
    /// Volume at idle, relative to full.
    public static let idleLevel = 0.3

    public let sampleRate: Double
    private let loop: [Float]
    /// Source samples per output sample at speed 1.
    private let step: Double
    public var target = Controls()
    public private(set) var current = Controls()
    private var position = 0.0

    /// `samples` at `sourceRate`, trimmed to `range` seconds (nil: all of it), played at `sampleRate`.
    /// Nil if what's left is too short to loop.
    public init?(samples: [Float], sourceRate: Double, range: ClosedRange<Double>? = nil, sampleRate: Double) {
        let n = samples.count
        let a = range.map { min(n, max(0, Int($0.lowerBound * sourceRate))) } ?? 0
        let b = range.map { min(n, max(a, Int($0.upperBound * sourceRate))) } ?? n
        let trimmed = Array(samples[a..<b])
        guard let loop = Self.loop(trimmed, fade: Int(0.15 * sourceRate)) else { return nil }
        self.loop = loop
        self.sampleRate = sampleRate
        step = sourceRate / sampleRate
    }

    /// The clip with its end crossfaded into its start (equal power), so it loops without a click.
    static func loop(_ s: [Float], fade: Int) -> [Float]? {
        let n = s.count
        guard fade > 0, n > fade * 4 else { return nil }
        var out = Array(s[0..<(n - fade)])
        for i in 0..<fade {
            let t = Double(i) / Double(fade)
            out[i] = Float(Double(s[i]) * sin(t * .pi / 2) + Double(s[n - fade + i]) * cos(t * .pi / 2))
        }
        return out
    }

    public var duration: Double { Double(loop.count) * step / sampleRate }

    /// The speed the clip plays at, for revs as a share of idle...redline.
    public static func speed(rev: Double) -> Double { idleSpeed + (fullSpeed - idleSpeed) * min(1, max(0, rev)) }

    public mutating func render(into out: UnsafeMutablePointer<Float>, count: Int) {
        let glide = 1 - exp(-1 / (0.08 * sampleRate))
        let n = Double(loop.count)
        for i in 0..<count {
            current.rpm += (target.rpm - current.rpm) * glide
            current.volume += (target.volume - current.volume) * glide
            // The revs, as a share of the range, set speed and level.
            let rev = min(1, max(0, (current.rpm - 800) / 6200))
            let k = Int(position), f = Float(position - Double(k))
            let x = loop[k] + (loop[(k + 1) % loop.count] - loop[k]) * f
            let level = (Self.idleLevel + (1 - Self.idleLevel) * rev) * current.volume
            out[i] = x * Float(level)
            position += step * Self.speed(rev: rev)
            if position >= n { position -= n }
        }
    }
}

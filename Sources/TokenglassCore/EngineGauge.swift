import Foundation

/// Turns token usage into an engine RPM.
///
/// Claude Code writes one log line per message, not per streamed token, so a message's tokens
/// arrive all at once. They go into a reservoir that drains exponentially over a couple of seconds,
/// which gives a believable "tokens per second" instead of a one-frame spike. RPM then follows that
/// rate with asymmetric smoothing: it rises quickly on bursts and falls slowly back to idle.
public struct EngineGauge: Sendable {
    public struct Tuning: Sendable, Equatable {
        public var idleRPM = 800.0
        public var maxRPM = 7000.0
        /// Time constant of the reservoir drain, in seconds.
        public var drain = 1.5
        /// Time constant of the RPM rise, in seconds.
        public var rise = 0.25
        /// Time constant of the RPM fall, in seconds.
        public var fall = 5.0
        /// Tokens per second that reach the redline.
        public var fullRate = 4000.0
        /// Shape of the log curve: smaller makes low rates rev higher.
        public var knee = 50.0

        public init() {}
    }

    public let tuning: Tuning
    public private(set) var rpm: Double
    /// Tokens per second released from the reservoir at the last tick.
    public private(set) var rate = 0.0
    private var reservoir = 0.0
    private var last: Date?

    public init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
        rpm = tuning.idleRPM
    }

    /// 0 at idle, 1 at the redline.
    public var load: Double { (rpm - tuning.idleRPM) / (tuning.maxRPM - tuning.idleRPM) }

    /// Tokens that count as work. Cache reads are left out: every message re-reads the whole
    /// conversation (often 100k+ tokens), which would keep the needle at the redline.
    public static func weight(_ t: TokenCounts) -> Int { t.input + t.output + t.write5m + t.write1h }

    public mutating func add(_ tokens: TokenCounts) { add(tokens: Self.weight(tokens)) }

    public mutating func add(tokens: Int) { reservoir += Double(max(0, tokens)) }

    /// The RPM a steady rate maps to: logarithmic, clamped to idle...max.
    public func targetRPM(forRate rate: Double) -> Double {
        let t = tuning
        guard rate > 0 else { return t.idleRPM }
        let x = log1p(rate / t.knee) / log1p(t.fullRate / t.knee)
        return t.idleRPM + (t.maxRPM - t.idleRPM) * min(1, max(0, x))
    }

    /// Advances the gauge to `now` and returns the new RPM.
    @discardableResult
    public mutating func tick(at now: Date) -> Double {
        defer { last = now }
        guard let last else { return rpm }
        // Long gaps (sleep, a stalled timer) behave like a long wait, nothing more.
        let dt = min(60, now.timeIntervalSince(last))
        guard dt > 0 else { return rpm }
        let released = reservoir * (1 - exp(-dt / tuning.drain))
        reservoir -= released
        if reservoir < 0.5 { reservoir = 0 }
        rate = released / dt
        let target = targetRPM(forRate: rate)
        let tau = target > rpm ? tuning.rise : tuning.fall
        rpm += (target - rpm) * (1 - exp(-dt / tau))
        rpm = min(tuning.maxRPM, max(tuning.idleRPM, rpm))
        return rpm
    }
}

/// What a tachometer shows, rounded to what can be drawn: the needle in whole degrees of a
/// 240° dial. Equal dials draw the same pixels, so a redraw can be skipped.
public struct EngineDial: Sendable, Equatable {
    public static let maxRPM = 7000.0
    /// Where the red zone starts.
    public static let redline = 6600.0
    public static let sweep = 240

    /// 0...sweep.
    public let needle: Int
    /// At or past the redline.
    public let limit: Bool

    public init(rpm: Double) {
        let frac = min(1, max(0, rpm / Self.maxRPM))
        needle = Int((frac * Double(Self.sweep)).rounded())
        limit = rpm >= Self.redline
    }

    /// The needle as a fraction of the dial.
    public var fraction: Double { Double(needle) / Double(Self.sweep) }
    public static var redFraction: Double { redline / maxRPM }
}

/// Silences the engine once it has idled for a while, like switching it off, and wakes it
/// when tokens flow again.
public struct EngineIdle: Sendable {
    /// Seconds of idling before the fade starts.
    public static let wait = 10.0
    /// Seconds the fade takes.
    public static let fade = 1.5

    /// 1 while running, falling to 0 as it switches off.
    public private(set) var gain = 1.0
    private var quietSince: Date?

    public init() {}

    public var asleep: Bool { gain == 0 }

    /// Whether the gauge is doing anything: tokens flowing, or revs still above idle.
    public static func busy(_ g: EngineGauge) -> Bool { g.rate >= 5 || g.rpm > g.tuning.idleRPM + 300 }

    /// `woke` is true on the update that ends a silence.
    public mutating func update(busy: Bool, at now: Date) -> (gain: Double, woke: Bool) {
        if busy {
            let woke = asleep
            quietSince = nil
            gain = 1
            return (gain, woke)
        }
        let since = quietSince ?? now
        quietSince = since
        let t = now.timeIntervalSince(since) - Self.wait
        gain = t <= 0 ? 1 : max(0, 1 - t / Self.fade)
        return (gain, false)
    }
}

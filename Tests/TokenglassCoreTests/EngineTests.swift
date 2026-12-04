import Foundation
import Testing
@testable import TokenglassCore

@Suite struct EngineGaugeTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Ticks at 30 Hz from `from` for `seconds`; returns every RPM seen.
    func run(_ g: inout EngineGauge, from: Double, seconds: Double) -> [Double] {
        var out: [Double] = []
        var s = from
        while s < from + seconds - 1e-9 {
            s += 1.0 / 30
            out.append(g.tick(at: t0.addingTimeInterval(s)))
        }
        return out
    }

    @Test func startsAtIdle() {
        var g = EngineGauge()
        #expect(g.rpm == 800)
        g.tick(at: t0)
        #expect(run(&g, from: 0, seconds: 5).allSatisfy { $0 == 800 })
        #expect(g.load == 0)
    }

    @Test func burstRisesFast() {
        var g = EngineGauge()
        g.tick(at: t0)
        g.add(tokens: 8000)
        let rpms = run(&g, from: 0, seconds: 1)
        // Within a second the needle is well up.
        #expect(rpms.max()! > 5000)
        // ...but not on the very first frame: the message's tokens are spread out.
        #expect(rpms[0] < 2500)
    }

    @Test func decaysSlowlyToIdle() {
        var g = EngineGauge()
        g.tick(at: t0)
        g.add(tokens: 8000)
        let rpms = run(&g, from: 0, seconds: 30)
        let peak = rpms.max()!
        let peakAt = rpms.firstIndex(of: peak)!
        // Two seconds after the peak it's still clearly revving.
        #expect(rpms[peakAt + 60] > 0.5 * peak)
        // Falling is monotonic once past the peak.
        #expect(zip(rpms[peakAt...], rpms[(peakAt + 1)...]).allSatisfy { $0 >= $1 })
        // And it ends back at (or within a hair of) idle.
        #expect(rpms.last! < 850)
    }

    @Test func staysWithinLimits() {
        var g = EngineGauge()
        g.tick(at: t0)
        var s = 0.0
        for _ in 0..<100 {
            g.add(tokens: 1_000_000)
            s += 0.1
            let r = g.tick(at: t0.addingTimeInterval(s))
            #expect(r >= 800 && r <= 7000)
        }
        #expect(g.rpm > 6900)
        #expect(g.load <= 1)
    }

    @Test func steadyTrafficHoldsMidRange() {
        var g = EngineGauge()
        g.tick(at: t0)
        var rpms: [Double] = []
        // A message of 1500 tokens every 3 s: an ordinary agent loop.
        for k in 0..<10 {
            g.add(tokens: 1500)
            rpms += run(&g, from: Double(k) * 3, seconds: 3)
        }
        let late = rpms.suffix(90)
        #expect(late.min()! > 1500)
        #expect(late.max()! < 6500)
    }

    @Test func cacheReadsDontCount() {
        let t = TokenCounts(input: 10, output: 200, write5m: 300, write1h: 40, cacheRead: 150_000)
        #expect(EngineGauge.weight(t) == 550)
        var g = EngineGauge()
        g.tick(at: t0)
        g.add(TokenCounts(cacheRead: 200_000))
        #expect(run(&g, from: 0, seconds: 2).allSatisfy { $0 == 800 })
    }

    @Test func rateMapIsMonotonicAndClamped() {
        let g = EngineGauge()
        #expect(g.targetRPM(forRate: 0) == 800)
        #expect(g.targetRPM(forRate: -5) == 800)
        #expect(g.targetRPM(forRate: 4000) == 7000)
        #expect(g.targetRPM(forRate: 1e9) == 7000)
        let rates = [1.0, 10, 100, 500, 1000, 3000]
        let rpms = rates.map(g.targetRPM(forRate:))
        #expect(zip(rpms, rpms.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func clockGoingBackwardsIsIgnored() {
        var g = EngineGauge()
        g.tick(at: t0)
        g.add(tokens: 5000)
        g.tick(at: t0.addingTimeInterval(0.5))
        let r = g.rpm
        #expect(g.tick(at: t0) == r)
    }
}

@Suite struct EngineTailTests {
    func line(_ id: String, output: Int) -> String {
        #"{"type":"assistant","timestamp":"2026-12-04T10:00:00.000Z","requestId":"r\#(id)","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":\#(output),"cache_read_input_tokens":9000}}}"#
    }

    @Test func readsOnlyNewCompleteLinesOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "s.jsonl").path(percentEncoded: false)
        try (line("old", output: 5) + "\n").write(toFile: path, atomically: false, encoding: .utf8)

        var tail = EngineTail()
        tail.follow(path, fromStart: false)
        #expect(tail.read().isEmpty)

        let h = try #require(FileHandle(forWritingAtPath: path))
        try h.seekToEnd()
        // Same message logged twice (two content blocks), plus a half-written line.
        try h.write(contentsOf: Data((line("a", output: 100) + "\n" + line("a", output: 100) + "\n" + #"{"type":"assist"#).utf8))
        let first = tail.read()
        #expect(first.map(\.tokens.output) == [100])

        try h.write(contentsOf: Data((#"ant"}"# + "\n" + line("b", output: 7) + "\n").utf8))
        try h.close()
        #expect(tail.read().map(\.tokens.output) == [7])
        #expect(tail.read().isEmpty)
    }

    @Test func newFileReadFromStart() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appending(path: "n.jsonl").path(percentEncoded: false)
        try (line("x", output: 42) + "\n").write(toFile: path, atomically: false, encoding: .utf8)
        var tail = EngineTail()
        tail.follow(path, fromStart: true)
        #expect(tail.read().map(\.tokens.output) == [42])
    }
}

@Suite struct EngineSamplerTests {
    /// A 100 Hz sine, `seconds` long, at 44.1 kHz.
    func sine(_ seconds: Double, hz: Double = 100) -> [Float] {
        (0..<Int(44100 * seconds)).map { Float(sin(2 * .pi * hz * Double($0) / 44100)) }
    }

    func play(_ s: inout EngineSampler, rpm: Double, seconds: Double) -> [Float] {
        s.target = .init(rpm: rpm, volume: 1)
        var out = [Float](repeating: 0, count: Int(44100 * seconds))
        out.withUnsafeMutableBufferPointer { s.render(into: $0.baseAddress!, count: $0.count) }
        return out
    }

    func crossings(_ s: ArraySlice<Float>) -> Int { zip(s, s.dropFirst()).count { $0 < 0 && $1 >= 0 } }
    func peak(_ s: ArraySlice<Float>) -> Float { s.map(abs).max()! }

    @Test func trimsToTheRangeAndLoopsWithoutTheFadeTail() throws {
        let s = try #require(EngineSampler(samples: sine(10), sourceRate: 44100, range: 1.5...7.5, sampleRate: 44100))
        // 6 s trimmed, minus the 0.15 s that's crossfaded into the start.
        #expect(abs(s.duration - 5.85) < 0.01)
        #expect(EngineSampler(samples: sine(0.3), sourceRate: 44100, sampleRate: 44100) == nil)
    }

    @Test func seamIsSmooth() throws {
        // The loop of a steady tone has no jump bigger than the tone's own steepest step.
        let loop = try #require(EngineSampler.loop(sine(2), fade: 6615))
        let steps = zip(loop, loop.dropFirst()).map { abs($1 - $0) } + [abs(loop[0] - loop.last!)]
        #expect(steps.max()! < 0.03)
    }

    @Test func redlinePlaysAtTheRecordingsOwnSpeedAndIdleSlowerAndQuieter() throws {
        var high = try #require(EngineSampler(samples: sine(5), sourceRate: 44100, sampleRate: 44100))
        var idle = try #require(EngineSampler(samples: sine(5), sourceRate: 44100, sampleRate: 44100))
        let h = play(&high, rpm: 7000, seconds: 2)[44100...]
        let i = play(&idle, rpm: 800, seconds: 2)[44100...]
        #expect(abs(crossings(h) - 100) <= 2)
        #expect(abs(crossings(i) - Int(100 * EngineSampler.idleSpeed)) <= 2)
        #expect(abs(peak(h) - 1) < 0.02)
        #expect(abs(peak(i) - Float(EngineSampler.idleLevel)) < 0.02)
    }

    @Test func resamplesToTheOutputRate() throws {
        var s = try #require(EngineSampler(samples: sine(5), sourceRate: 44100, sampleRate: 48000))
        s.target = .init(rpm: 7000, volume: 1)
        var out = [Float](repeating: 0, count: 96000)
        out.withUnsafeMutableBufferPointer { s.render(into: $0.baseAddress!, count: $0.count) }
        // Still 100 Hz: 100 crossings in the second second at 48 kHz.
        #expect(abs(crossings(out[48000...]) - 100) <= 2)
    }
}

@Suite struct EngineDialTests {
    @Test func needleIsClampedToTheSweep() {
        #expect(EngineDial(rpm: 0).needle == 0)
        #expect(EngineDial(rpm: 7000).needle == EngineDial.sweep)
        #expect(EngineDial(rpm: 99_999).needle == EngineDial.sweep)
        #expect(EngineDial(rpm: -5).fraction == 0)
    }

    @Test func tinyChangesDrawTheSameDial() {
        #expect(EngineDial(rpm: 3500) == EngineDial(rpm: 3505))
        #expect(EngineDial(rpm: 3500) != EngineDial(rpm: 3600))
    }

    @Test func limitStartsAtTheRedline() {
        #expect(!EngineDial(rpm: 6599).limit)
        #expect(EngineDial(rpm: 6600).limit)
    }
}

@Suite struct EngineIdleTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func fadesOutAfterIdlingAndWakesOnTokens() {
        var idle = EngineIdle()
        #expect(idle.update(busy: false, at: t0).gain == 1)
        #expect(idle.update(busy: false, at: t0.addingTimeInterval(EngineIdle.wait)).gain == 1)
        let mid = idle.update(busy: false, at: t0.addingTimeInterval(EngineIdle.wait + EngineIdle.fade / 2)).gain
        #expect(mid > 0.4 && mid < 0.6)
        #expect(idle.update(busy: false, at: t0.addingTimeInterval(EngineIdle.wait + EngineIdle.fade)).gain == 0)
        #expect(idle.asleep)
        let wake = idle.update(busy: true, at: t0.addingTimeInterval(60))
        #expect(wake.gain == 1 && wake.woke)
        #expect(!idle.update(busy: true, at: t0.addingTimeInterval(61)).woke)
    }

    @Test func activityRestartsTheWait() {
        var idle = EngineIdle()
        _ = idle.update(busy: false, at: t0)
        _ = idle.update(busy: true, at: t0.addingTimeInterval(9))
        _ = idle.update(busy: false, at: t0.addingTimeInterval(10))
        #expect(idle.update(busy: false, at: t0.addingTimeInterval(19)).gain == 1)
    }

    @Test func gaugeIsQuietOnceSettled() {
        var g = EngineGauge()
        let t0 = Date(timeIntervalSince1970: 0)
        g.tick(at: t0)
        g.add(tokens: 3000)
        g.tick(at: t0.addingTimeInterval(0.5))
        #expect(EngineIdle.busy(g))
        var s = 0.5
        while s < 60 { s += 1.0 / 30; g.tick(at: t0.addingTimeInterval(s)) }
        #expect(!EngineIdle.busy(g))
    }
}

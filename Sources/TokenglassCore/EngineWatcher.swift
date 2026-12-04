import Foundation

/// Reads only what was appended to a set of log files since the last call.
/// It keeps its positions in memory; nothing is written to the store.
public struct EngineTail: Sendable {
    struct Tracked: Sendable {
        var inode: UInt64
        var offset: UInt64
        var modified: Date
    }

    private var files: [String: Tracked] = [:]
    /// Recent message keys: a message with several content blocks is logged once per block,
    /// each line repeating the same usage.
    private var seen: Set<String> = []
    private var seenOrder: [String] = []
    private let maxRead: Int

    public init(maxRead: Int = 8 << 20) { self.maxRead = maxRead }

    public var paths: [String] { files.keys.sorted() }

    /// Starts following `path`. With `fromStart` false, what's already in it is skipped.
    public mutating func follow(_ path: String, fromStart: Bool) {
        guard files[path] == nil, let info = Self.info(path) else { return }
        files[path] = Tracked(inode: info.inode, offset: fromStart ? 0 : info.size, modified: info.modified)
    }

    public mutating func forget(_ path: String) { files[path] = nil }

    /// Files whose last write is older than `date`.
    public func idle(before date: Date) -> [String] { files.filter { $0.value.modified < date }.map(\.key) }

    /// Usage from complete lines appended since the last read. A half-written last line waits.
    public mutating func read() -> [UsageRecord] {
        var out: [UsageRecord] = []
        for path in files.keys {
            guard var t = files[path], let info = Self.info(path) else { files[path] = nil; continue }
            t.modified = info.modified
            // Replaced or truncated: skip to the end, don't replay it.
            if info.inode != t.inode || info.size < t.offset { t = Tracked(inode: info.inode, offset: info.size, modified: info.modified) }
            if info.size > t.offset, let h = FileHandle(forReadingAtPath: path) {
                defer { try? h.close() }
                try? h.seek(toOffset: t.offset)
                let data = (try? h.read(upToCount: Int(min(UInt64(maxRead), info.size - t.offset)))) ?? Data()
                if let end = data.lastIndex(of: 10) {
                    for line in data[data.startIndex...end].split(separator: 10) {
                        for case .usage(let u) in LogParser.parse(line: line, needsCwd: false) where remember(u.key) { out.append(u) }
                    }
                    t.offset += UInt64(data.distance(from: data.startIndex, to: end) + 1)
                } else if data.count >= maxRead {
                    // One enormous line: give up on it rather than stall.
                    t.offset += UInt64(data.count)
                }
            }
            files[path] = t
        }
        return out
    }

    private mutating func remember(_ key: String) -> Bool {
        guard seen.insert(key).inserted else { return false }
        seenOrder.append(key)
        if seenOrder.count > 4000 {
            for k in seenOrder.prefix(2000) { seen.remove(k) }
            seenOrder.removeFirst(2000)
        }
        return true
    }

    struct Info { var inode: UInt64; var size: UInt64; var modified: Date; var birth: Date }

    static func info(_ path: String) -> Info? {
        var s = stat()
        guard stat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        func date(_ t: timespec) -> Date { Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_nsec) * 1e-9) }
        return Info(inode: s.st_ino, size: UInt64(s.st_size), modified: date(s.st_mtimespec), birth: date(s.st_birthtimespec))
    }
}

/// Watches Claude Code's log folders and reports the usage of each new message as it's written.
/// Independent of the periodic scan: it never touches the store.
public final class EngineWatcher: @unchecked Sendable {
    /// Files written to within this window are followed.
    public static let activeWindow: TimeInterval = 15 * 60

    private let roots: [URL]
    private let interval: TimeInterval
    private let rescanEvery: TimeInterval
    private let onUsage: @Sendable ([UsageRecord]) -> Void
    // Everything below is touched only on `queue`.
    private let queue = DispatchQueue(label: "tokenglass.engine-watcher", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var tail = EngineTail()
    private var started = Date.distantPast
    private var lastScan = Date.distantPast

    public init(roots: [URL], interval: TimeInterval = 0.5, rescanEvery: TimeInterval = 5,
                onUsage: @escaping @Sendable ([UsageRecord]) -> Void) {
        self.roots = roots
        self.interval = interval
        self.rescanEvery = rescanEvery
        self.onUsage = onUsage
    }

    deinit { timer?.cancel() }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            started = Date()
            tail = EngineTail()
            lastScan = .distantPast
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(50))
            t.setEventHandler { [weak self] in self?.poll() }
            timer = t
            t.resume()
        }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
        }
    }

    private func poll() {
        let now = Date()
        if now.timeIntervalSince(lastScan) >= rescanEvery {
            lastScan = now
            rescan(now)
        }
        let records = tail.read()
        if !records.isEmpty { onUsage(records) }
    }

    /// Picks up new and newly active files, drops quiet ones.
    private func rescan(_ now: Date) {
        let cutoff = now.addingTimeInterval(-Self.activeWindow)
        for path in tail.idle(before: cutoff) { tail.forget(path) }
        for root in roots {
            let base = root.path(percentEncoded: false)
            guard let e = FileManager.default.enumerator(atPath: base) else { continue }
            while let rel = e.nextObject() as? String {
                guard rel.hasSuffix(".jsonl") else { continue }
                let path = (base as NSString).appendingPathComponent(rel)
                guard let info = EngineTail.info(path), info.modified >= cutoff else { continue }
                // A file born after we started is all new; an older one's history is skipped.
                tail.follow(path, fromStart: info.birth >= started)
            }
        }
    }
}

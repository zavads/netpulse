import Foundation
import Combine
import AppKit

/// One measurement interval: bytes transferred over `dur` seconds ending at `time`.
struct SpeedSample: Identifiable {
    var time: Date
    var rx: Double      // bytes in this interval
    var tx: Double
    var dur: Double     // actual interval length in seconds (~1)
    var id: Date { time }
    var rxRate: Double { rx / max(dur, 0.05) }
    var txRate: Double { tx / max(dur, 0.05) }
}

/// Bytes transferred within one specific minute.
struct MinuteBucket: Codable, Identifiable {
    var time: Date
    var rx: Double
    var tx: Double
    var id: Date { time }
}

/// Bytes transferred within one hour on one specific network.
struct NetBucket: Codable, Identifiable {
    var time: Date
    var rx: Double
    var tx: Double
    var network: String
    var id: String { "\(time.timeIntervalSinceReferenceDate)|\(network)" }
}

final class TrafficMonitor: ObservableObject {
    static let shared = TrafficMonitor()

    // MARK: - Published state (mutated on the main thread only)

    @Published private(set) var downSpeed: Double = 0   // bytes/sec, normalized by real elapsed time
    @Published private(set) var upSpeed: Double = 0
    @Published private(set) var connection = ConnectionInfo()
    @Published private(set) var locationAuthorized: Bool = false
    /// Interval samples for the last hour (bytes + duration).
    @Published private(set) var secondSamples: [SpeedSample] = []
    /// Per-minute buckets for the last 24 hours.
    @Published private(set) var minuteBuckets: [MinuteBucket] = []
    /// Per-hour, per-network buckets kept long-term (age-trimmed to ~400 days).
    @Published private(set) var hourBuckets: [NetBucket] = []
    @Published private(set) var trackingSince: Date = Date()

    // MARK: - Internals

    private var timer: Timer?
    private var lastPerIf: [String: NetCounters]?
    private var lastTickTime: Date?
    private var currentMinuteStart = Date()
    private var currentMinuteRx: Double = 0
    private var currentMinuteTx: Double = 0
    private var currentHourStart = Date()
    private var currentHourNets: [String: (rx: Double, tx: Double)] = [:]
    private var ticksSinceSave = 0
    private let connectionMonitor = ConnectionMonitor()
    private let maxAge: TimeInterval = 400 * 86400
    private let maxHourBuckets = 24 * 400 * 6   // hard safety cap only
    private let saveQueue = DispatchQueue(label: "netpulse.save", qos: .utility)

    private init() {
        currentMinuteStart = Self.minuteStart(Date())
        currentHourStart = Self.hourStart(Date())
        loadHistory()
        connectionMonitor.onChange = { [weak self] info in
            self?.connection = info
            WiFiWatch.shared.refresh()
        }
        connectionMonitor.onLocationAuthChange = { [weak self] ok in
            self?.locationAuthorized = ok
        }
        connectionMonitor.start()
        lastPerIf = NetStats.perInterface()
        lastTickTime = Date()

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t

        // Sleep/wake: flush before sleeping, re-baseline after waking so the
        // whole sleep period is never booked as one giant 1-second sample.
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.flushAndSaveSync()
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebaseline()
        }
    }

    func requestOrOpenLocationSettings() {
        connectionMonitor.requestOrOpenLocationSettings()
    }

    private func rebaseline() {
        lastPerIf = NetStats.perInterface()
        lastTickTime = Date()
        downSpeed = 0
        upSpeed = 0
    }

    // MARK: - Once-a-second tick

    private func tick() {
        let ts = Date()
        guard let now = NetStats.perInterface() else { return }
        defer {
            lastPerIf = now
            lastTickTime = ts
        }
        guard let prev = lastPerIf, let lastT = lastTickTime else { return }
        let elapsed = ts.timeIntervalSince(lastT)
        guard elapsed > 0.05 else { return }

        // Per-interface clamped deltas: an interface that vanished contributes
        // nothing, a newly appeared one is baseline-only, a reset one is skipped.
        var dRx = 0.0, dTx = 0.0
        for (name, cur) in now {
            guard let p = prev[name] else { continue }
            if cur.rx >= p.rx { dRx += Double(cur.rx - p.rx) }
            if cur.tx >= p.tx { dTx += Double(cur.tx - p.tx) }
        }

        advanceBoundaries(ts)

        if elapsed > 5 {
            // Long gap (sleep, heavy coalescing): the delta spans an unknown
            // period on an unknown network — drop it rather than fake a spike.
            downSpeed = 0
            upSpeed = 0
            return
        }

        downSpeed = dRx / elapsed
        upSpeed = dTx / elapsed

        secondSamples.append(SpeedSample(time: ts, rx: dRx, tx: dTx, dur: elapsed))
        let hourAgo = ts.addingTimeInterval(-3600)
        if let cut = secondSamples.firstIndex(where: { $0.time >= hourAgo }), cut > 0 {
            secondSamples.removeFirst(cut)
        } else if secondSamples.first.map({ $0.time < hourAgo }) == true {
            secondSamples.removeAll()
        }

        currentMinuteRx += dRx
        currentMinuteTx += dTx

        if dRx > 0 || dTx > 0 {
            let label = connection.trafficLabel
            var e = currentHourNets[label] ?? (0, 0)
            e.rx += dRx
            e.tx += dTx
            currentHourNets[label] = e
        }

        ticksSinceSave += 1
        if ticksSinceSave >= 60 {
            ticksSinceSave = 0
            saveRecent()
        }
    }

    /// Flush finished minute/hour accumulators when their period has passed.
    private func advanceBoundaries(_ ts: Date) {
        let minute = Self.minuteStart(ts)
        if minute != currentMinuteStart {
            if currentMinuteRx > 0 || currentMinuteTx > 0 {
                minuteBuckets.append(MinuteBucket(time: currentMinuteStart, rx: currentMinuteRx, tx: currentMinuteTx))
            }
            pruneMinuteBuckets(now: ts)
            currentMinuteStart = minute
            currentMinuteRx = 0
            currentMinuteTx = 0
        }
        let hour = Self.hourStart(ts)
        if hour != currentHourStart {
            flushCurrentHour()
            currentHourStart = hour
        }
    }

    private func flushCurrentHour() {
        var changed = false
        for (network, v) in currentHourNets where v.rx > 0 || v.tx > 0 {
            hourBuckets.append(NetBucket(time: currentHourStart, rx: v.rx, tx: v.tx, network: network))
            changed = true
        }
        currentHourNets = [:]
        guard changed else { return }
        hourBuckets.sort { $0.time < $1.time }
        trimHourBuckets()
        saveHours()
    }

    private func trimHourBuckets() {
        let cutoff = Date().addingTimeInterval(-maxAge)
        if let first = hourBuckets.first, first.time < cutoff {
            hourBuckets.removeAll { $0.time < cutoff }
            if let oldest = hourBuckets.first?.time, oldest > trackingSince {
                trackingSince = oldest
            }
        }
        if hourBuckets.count > maxHourBuckets {
            hourBuckets.removeFirst(hourBuckets.count - maxHourBuckets)
        }
    }

    private func pruneMinuteBuckets(now: Date) {
        let dayAgo = now.addingTimeInterval(-86400)
        if minuteBuckets.allSatisfy({ $0.time < dayAgo }) {
            minuteBuckets.removeAll()
        } else if let cut = minuteBuckets.firstIndex(where: { $0.time >= dayAgo }), cut > 0 {
            minuteBuckets.removeFirst(cut)
        }
    }

    static func minuteStart(_ d: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }

    static func hourStart(_ d: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / 3600).rounded(.down) * 3600)
    }

    // MARK: - Queries

    /// All hour buckets including the current partial hour — for statistics.
    func allHourBuckets() -> [NetBucket] {
        var result = hourBuckets
        for (network, v) in currentHourNets where v.rx > 0 || v.tx > 0 {
            result.append(NetBucket(time: currentHourStart, rx: v.rx, tx: v.tx, network: network))
        }
        return result
    }

    /// The in-progress minute, for gap-free charting.
    func currentMinutePartial() -> (start: Date, rx: Double, tx: Double, seconds: Double) {
        (currentMinuteStart, currentMinuteRx, currentMinuteTx,
         max(Date().timeIntervalSince(currentMinuteStart), 1))
    }

    /// (received, sent) bytes over the last `seconds` seconds.
    func usage(last seconds: TimeInterval) -> (rx: Double, tx: Double) {
        let cutoff = Date().addingTimeInterval(-seconds)
        if seconds <= 3600 {
            var rx = 0.0, tx = 0.0
            for s in secondSamples where s.time >= cutoff {
                rx += s.rx
                tx += s.tx
            }
            return (rx, tx)
        } else {
            var rx = currentMinuteRx, tx = currentMinuteTx
            for b in minuteBuckets where b.time >= cutoff {
                rx += b.rx
                tx += b.tx
            }
            return (rx, tx)
        }
    }

    /// (received, sent) since the start of today.
    func usageToday() -> (rx: Double, tx: Double) {
        let start = Calendar.current.startOfDay(for: Date())
        var rx = currentMinuteRx, tx = currentMinuteTx
        for b in minuteBuckets where b.time >= start {
            rx += b.rx
            tx += b.tx
        }
        return (rx, tx)
    }

    func resetStatistics() {
        secondSamples.removeAll()
        minuteBuckets.removeAll()
        hourBuckets.removeAll()
        currentMinuteRx = 0
        currentMinuteTx = 0
        currentHourNets = [:]
        trackingSince = Date()
        saveHours()
        saveRecent()
        NotificationCenter.default.post(name: .statsDidReset, object: nil)
    }

    // MARK: - Persistence
    // Split into two files so the large long-term history is rewritten only
    // when it actually changes (once per hour), while the small volatile state
    // is saved every minute.

    private struct HoursFile: Codable {
        var trackingSince: Date
        var hourBuckets: [NetBucket]
    }

    private struct RecentFile: Codable {
        var minuteBuckets: [MinuteBucket]
        var currentMinute: MinuteBucket?
        var currentHour: [NetBucket]
    }

    // Legacy single-file format (pre-split).
    private struct LegacyHistoryFile: Codable {
        var trackingSince: Date
        var buckets: [MinuteBucket]
        var hourBuckets: [MinuteBucket]?
        var netBuckets: [NetBucket]?
    }

    private static var dirURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetPulse", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var hoursURL: URL { dirURL.appendingPathComponent("hours.json") }
    private static var recentURL: URL { dirURL.appendingPathComponent("recent.json") }
    private static var legacyURL: URL { dirURL.appendingPathComponent("history.json") }

    private func makeHoursFile() -> HoursFile {
        HoursFile(trackingSince: trackingSince, hourBuckets: hourBuckets)
    }

    private func makeRecentFile() -> RecentFile {
        let partial: MinuteBucket? = (currentMinuteRx > 0 || currentMinuteTx > 0)
            ? MinuteBucket(time: currentMinuteStart, rx: currentMinuteRx, tx: currentMinuteTx)
            : nil
        let hourEntries = currentHourNets
            .filter { $0.value.rx > 0 || $0.value.tx > 0 }
            .map { NetBucket(time: currentHourStart, rx: $0.value.rx, tx: $0.value.tx, network: $0.key) }
        return RecentFile(minuteBuckets: minuteBuckets, currentMinute: partial, currentHour: hourEntries)
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) {
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func saveHours() {
        let file = makeHoursFile()
        saveQueue.async { Self.write(file, to: Self.hoursURL) }
    }

    private func saveRecent() {
        let file = makeRecentFile()
        saveQueue.async { Self.write(file, to: Self.recentURL) }
    }

    /// Synchronous flush used on quit and before sleep — waits for completion.
    func flushAndSaveSync() {
        let hours = makeHoursFile()
        let recent = makeRecentFile()
        saveQueue.sync {
            Self.write(hours, to: Self.hoursURL)
            Self.write(recent, to: Self.recentURL)
        }
    }

    private func loadHistory() {
        let fm = FileManager.default
        var loadedHours = false

        if let data = try? Data(contentsOf: Self.hoursURL),
           let file = try? JSONDecoder().decode(HoursFile.self, from: data) {
            trackingSince = file.trackingSince
            hourBuckets = file.hourBuckets.sorted { $0.time < $1.time }
            loadedHours = true
        }

        if let data = try? Data(contentsOf: Self.recentURL),
           let file = try? JSONDecoder().decode(RecentFile.self, from: data) {
            let dayAgo = Date().addingTimeInterval(-86400)
            minuteBuckets = file.minuteBuckets.filter { $0.time >= dayAgo }
            if let pm = file.currentMinute {
                if pm.time == currentMinuteStart {
                    currentMinuteRx = pm.rx
                    currentMinuteTx = pm.tx
                } else if pm.time >= dayAgo, minuteBuckets.last.map({ $0.time < pm.time }) ?? true {
                    minuteBuckets.append(pm)
                }
            }
            for e in file.currentHour {
                if e.time == currentHourStart {
                    var v = currentHourNets[e.network] ?? (0, 0)
                    v.rx += e.rx
                    v.tx += e.tx
                    currentHourNets[e.network] = v
                } else {
                    hourBuckets.append(e)
                }
            }
            hourBuckets.sort { $0.time < $1.time }
        }

        if !loadedHours, let data = try? Data(contentsOf: Self.legacyURL),
           let file = try? JSONDecoder().decode(LegacyHistoryFile.self, from: data) {
            // One-time migration from the old single-file format.
            trackingSince = file.trackingSince
            let dayAgo = Date().addingTimeInterval(-86400)
            if minuteBuckets.isEmpty {
                minuteBuckets = file.buckets.filter { $0.time >= dayAgo }
            }
            if let nb = file.netBuckets {
                hourBuckets = nb.sorted { $0.time < $1.time }
            } else if let hb = file.hourBuckets {
                hourBuckets = hb.sorted { $0.time < $1.time }
                    .map { NetBucket(time: $0.time, rx: $0.rx, tx: $0.tx, network: "Unknown") }
            }
            while let last = hourBuckets.last, last.time == currentHourStart {
                var v = currentHourNets[last.network] ?? (0, 0)
                v.rx += last.rx
                v.tx += last.tx
                currentHourNets[last.network] = v
                hourBuckets.removeLast()
            }
            saveHours()
            saveRecent()
            try? fm.removeItem(at: Self.legacyURL)
            loadedHours = true
        }

        if !loadedHours {
            trackingSince = Date()
        }
        trimHourBuckets()
    }
}

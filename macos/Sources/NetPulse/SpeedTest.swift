import Foundation
import Combine

/// Full bandwidth test against Cloudflare's speed endpoints:
/// ping (min/avg), jitter, download, upload, loaded latency (bufferbloat),
/// server location, public IP and data used.
final class SpeedTester: NSObject, ObservableObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    static let shared = SpeedTester()

    enum Phase: Equatable {
        case idle, ping, download, upload, failed
    }

    // Published state is only mutated on the main queue.
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var pingMs: Double?
    @Published private(set) var jitterMs: Double?
    @Published private(set) var downMbps: Double?
    @Published private(set) var upMbps: Double?
    @Published private(set) var loadedDownMs: Double?
    @Published private(set) var loadedUpMs: Double?
    @Published private(set) var serverLocation: String?
    @Published private(set) var clientIP: String?
    @Published private(set) var dataUsedBytes: Double = 0
    @Published private(set) var lastRun: Date?

    var isRunning: Bool { phase == .ping || phase == .download || phase == .upload }

    // MARK: - Internals

    private let stateLock = NSLock()
    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }
    private var runTask: Task<Void, Never>?
    private var currentTask: URLSessionTask?

    private var byteCount: Int64 = 0
    private var stageStart: CFAbsoluteTime = 0
    private var stageCap: CFAbsoluteTime = 8
    private var lastUIUpdate: CFAbsoluteTime = 0
    private var continuation: CheckedContinuation<Void, Never>?
    private var liveUpdate: ((Double) -> Void)?
    /// Timing starts at the FIRST byte of the stage, so TTFB on slow links
    /// doesn't drag the measured speed down.
    private var gotFirstByte = false

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 15
        cfg.networkServiceType = .responsiveData
        return URLSession(configuration: cfg, delegate: self, delegateQueue: {
            let q = OperationQueue()
            q.maxConcurrentOperationCount = 1
            return q
        }())
    }()

    private lazy var plainSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 10
        return URLSession(configuration: cfg)
    }()

    private let pingURL = URL(string: "https://speed.cloudflare.com/__down?bytes=0")!
    // Cloudflare rejects __down requests above ~50 MB with 403 — stream 50 MB chunks in a loop.
    private let downURL = URL(string: "https://speed.cloudflare.com/__down?bytes=50000000")!
    private let upURL = URL(string: "https://speed.cloudflare.com/__up")!
    private let traceURL = URL(string: "https://speed.cloudflare.com/cdn-cgi/trace")!

    // MARK: - Control

    func start() {
        guard !isRunning else { return }
        pingMs = nil
        jitterMs = nil
        downMbps = nil
        upMbps = nil
        loadedDownMs = nil
        loadedUpMs = nil
        serverLocation = nil
        clientIP = nil
        dataUsedBytes = 0
        runTask = Task { [weak self] in
            await self?.run()
        }
    }

    func cancel() {
        stateLock.lock()
        let rTask = runTask
        runTask = nil
        let cTask = currentTask
        stateLock.unlock()

        rTask?.cancel()
        cTask?.cancel()
        DispatchQueue.main.async {
            if self.isRunning { self.phase = .idle }
        }
    }

    // MARK: - Test flow

    private func run() async {
        await setPhase(.ping)
        do {
            await fetchServerInfo()

            // Warm-up opens the TLS connection, then 8 measured round-trips.
            _ = try? await plainSession.data(from: pingURL)
            var pings: [Double] = []
            for _ in 0..<8 {
                if Task.isCancelled { return }
                let t0 = CFAbsoluteTimeGetCurrent()
                _ = try await plainSession.data(from: pingURL)
                pings.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            }
            let best = pings.min() ?? 0
            // Jitter: mean absolute difference between consecutive pings (Ookla-style).
            var jitter = 0.0
            if pings.count > 1 {
                var sum = 0.0
                for i in 1..<pings.count { sum += abs(pings[i] - pings[i - 1]) }
                jitter = sum / Double(pings.count - 1)
            }
            let jitterOut = jitter
            await MainActor.run {
                self.pingMs = best
                self.jitterMs = jitterOut
            }

            if Task.isCancelled { return }
            await setPhase(.download)
            let downPinger = loadedPinger()
            let (down, downBytes) = await measureDownload()
            downPinger.cancel()
            let downLoaded = await downPinger.value
            await MainActor.run {
                self.downMbps = down
                self.loadedDownMs = Self.median(downLoaded)
                self.dataUsedBytes += Double(downBytes)
            }

            if Task.isCancelled { return }
            await setPhase(.upload)
            let upPinger = loadedPinger()
            let (up, upBytes) = await measureUpload()
            upPinger.cancel()
            let upLoaded = await upPinger.value
            await MainActor.run {
                self.upMbps = up
                self.loadedUpMs = Self.median(upLoaded)
                self.dataUsedBytes += Double(upBytes)
            }

            await MainActor.run {
                self.lastRun = Date()
                self.phase = (self.downMbps == nil && self.upMbps == nil) ? .failed : .idle
                if self.phase == .idle {
                    SpeedTestHistory.shared.add(SpeedTestRecord(
                        date: self.lastRun ?? Date(),
                        network: TrafficMonitor.shared.connection.trafficLabel,
                        downMbps: self.downMbps, upMbps: self.upMbps,
                        pingMs: self.pingMs, jitterMs: self.jitterMs,
                        loadedDownMs: self.loadedDownMs, loadedUpMs: self.loadedUpMs,
                        server: self.serverLocation, ip: self.clientIP,
                        dataUsed: self.dataUsedBytes))
                }
            }
        } catch {
            await MainActor.run { self.phase = Task.isCancelled ? .idle : .failed }
        }
    }

    private func setPhase(_ p: Phase) async {
        await MainActor.run { self.phase = p }
    }

    /// "NRT · Cloudflare" and the public IP from cdn-cgi/trace.
    private func fetchServerInfo() async {
        guard let (data, _) = try? await plainSession.data(from: traceURL),
              let text = String(data: data, encoding: .utf8) else { return }
        var colo = "", ip = ""
        for line in text.split(separator: "\n") {
            let kv = line.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            if kv[0] == "colo" { colo = String(kv[1]) }
            if kv[0] == "ip" { ip = String(kv[1]) }
        }
        let coloOut = colo, ipOut = ip
        await MainActor.run {
            if !coloOut.isEmpty { self.serverLocation = "\(coloOut) · Cloudflare" }
            if !ipOut.isEmpty { self.clientIP = ipOut }
        }
    }

    /// Small pings every 400 ms while a transfer saturates the link — loaded latency.
    private func loadedPinger() -> Task<[Double], Never> {
        Task { [plainSession, pingURL] in
            var arr: [Double] = []
            while !Task.isCancelled {
                let t0 = CFAbsoluteTimeGetCurrent()
                if (try? await plainSession.data(from: pingURL)) != nil, !Task.isCancelled {
                    arr.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
                }
                do { try await Task.sleep(nanoseconds: 400_000_000) } catch { break }
            }
            return arr
        }
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
    }

    private func measureDownload() async -> (Double?, Int64) {
        withStateLock {
            byteCount = 0
            gotFirstByte = false
            stageCap = 8
            lastUIUpdate = 0
            liveUpdate = { [weak self] mbps in self?.downMbps = mbps }
            stageStart = CFAbsoluteTimeGetCurrent()
        }

        while !Task.isCancelled {
            let (shouldContinue, before) = withStateLock {
                (CFAbsoluteTimeGetCurrent() - stageStart < stageCap, byteCount)
            }
            if !shouldContinue { break }

            let reqStart = CFAbsoluteTimeGetCurrent()
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let t = session.dataTask(with: downURL)
                withStateLock {
                    continuation = cont
                    currentTask = t
                }
                t.resume()
            }
            // A request that ends almost immediately with almost no data means
            // the server is refusing us — stop instead of hammering it.
            let delta = withStateLock { byteCount - before }
            if delta < 10_000, CFAbsoluteTimeGetCurrent() - reqStart < 0.5 {
                break
            }
        }
        let (totalBytes, elapsed) = withStateLock {
            liveUpdate = nil
            return (byteCount, CFAbsoluteTimeGetCurrent() - stageStart)
        }
        guard elapsed > 1.0, totalBytes > 30_000 else { return (nil, totalBytes) }
        return (Double(totalBytes) * 8 / elapsed / 1_000_000, totalBytes)
    }

    private func measureUpload() async -> (Double?, Int64) {
        // One reusable 24 MB random buffer, POSTed repeatedly over the same connection.
        let chunkSize = 24 * 1024 * 1024
        var chunk = Data(count: chunkSize)
        chunk.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress {
                arc4random_buf(base, chunkSize)
            }
        }
        withStateLock {
            byteCount = 0
            gotFirstByte = false
            stageCap = 6
            lastUIUpdate = 0
            liveUpdate = { [weak self] mbps in self?.upMbps = mbps }
            stageStart = CFAbsoluteTimeGetCurrent()
        }

        while !Task.isCancelled {
            let (shouldContinue, before) = withStateLock {
                (CFAbsoluteTimeGetCurrent() - stageStart < stageCap, byteCount)
            }
            if !shouldContinue { break }

            var req = URLRequest(url: upURL)
            req.httpMethod = "POST"
            let reqStart = CFAbsoluteTimeGetCurrent()
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let t = session.uploadTask(with: req, from: chunk)
                withStateLock {
                    continuation = cont
                    currentTask = t
                }
                t.resume()
            }
            let delta = withStateLock { byteCount - before }
            if delta < 10_000, CFAbsoluteTimeGetCurrent() - reqStart < 0.5 {
                break
            }
        }
        let (totalBytes, elapsed) = withStateLock {
            liveUpdate = nil
            return (byteCount, CFAbsoluteTimeGetCurrent() - stageStart)
        }
        guard elapsed > 1.0, totalBytes > 30_000 else { return (nil, totalBytes) }
        return (Double(totalBytes) * 8 / elapsed / 1_000_000, totalBytes)
    }

    private func recordBytesAndCheckCap(_ delta: Int64) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        var mbpsToPush: Double?
        var updateClosure: ((Double) -> Void)?
        var exceeded = false

        stateLock.lock()
        if !gotFirstByte {
            gotFirstByte = true
            stageStart = now
        }
        byteCount += delta
        if now - lastUIUpdate > 0.25 {
            lastUIUpdate = now
            let elapsed = max(now - stageStart, 0.05)
            mbpsToPush = Double(byteCount) * 8 / elapsed / 1_000_000
            updateClosure = liveUpdate
        }
        exceeded = (now - stageStart > stageCap)
        stateLock.unlock()

        if let mbps = mbpsToPush, let update = updateClosure {
            DispatchQueue.main.async { update(mbps) }
        }
        return exceeded
    }

    // MARK: - URLSession delegates (delegate queue, not main)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if recordBytesAndCheckCap(Int64(data.count)) {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        if recordBytesAndCheckCap(bytesSent) {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        stateLock.lock()
        currentTask = nil
        let cont = continuation
        continuation = nil
        stateLock.unlock()
        cont?.resume()
    }
}

import SwiftUI
import Charts
import AppKit
import ServiceManagement

enum ChartRange: String, CaseIterable, Identifiable {
    case fiveMin = "5 min"
    case hour = "1 h"
    case day = "24 h"
    case all = "All"
    var id: String { rawValue }
}

struct PopoverView: View {
    @EnvironmentObject var monitor: TrafficMonitor
    @ViewState private var range: ChartRange = .fiveMin
    @ObservedObject private var tester = SpeedTester.shared
    @ViewState private var meteredConfirm = false
    let openSettings: () -> Void

    private let downColor = Color.blue
    private let upColor = Color.green

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            WiFiPanel()
            speedCards
            chartSection
            usageGrid
            speedTestSection
            footer
        }
        .padding(16)
        .frame(width: 380)
    }

    // MARK: - Шапка

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: connectionGradient,
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 36, height: 36)
                Image(systemName: monitor.connection.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(monitor.connection.name)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(monitor.connection.kindTitle)
                    if monitor.connection.isExpensive {
                        Text("· metered")
                            .foregroundStyle(.orange)
                    }
                    if monitor.connection.isConstrained {
                        Text("· low data")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !monitor.connection.addressLine.isEmpty {
                    Text(monitor.connection.addressLine)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if monitor.connection.kind == .wifi && !monitor.locationAuthorized {
                    Button {
                        monitor.requestOrOpenLocationSettings()
                    } label: {
                        Label("Allow Location for Wi-Fi SSID", systemImage: "location.slash")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
            Button(action: openSettings) {
                Label("Settings", systemImage: "gearshape")
            }
            .controlSize(.small)
            .help("Open NetPulse settings")
            Menu {
                Button("Statistics…") {
                    NotificationCenter.default.post(name: .openStatsWindow, object: nil)
                }
                Divider()
                Button("Reset statistics") {
                    monitor.resetStatistics()
                }
                Divider()
                Button("Quit NetPulse") {
                    NSApp.terminate(nil)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private var connectionGradient: [Color] {
        switch monitor.connection.kind {
        case .offline: return [Color.gray, Color.gray.opacity(0.7)]
        case .wifi: return monitor.connection.isExpensive
            ? [Color.orange, Color.pink]
            : [Color.blue, Color.cyan]
        case .iphoneUSB, .cellular: return [Color.orange, Color.pink]
        case .wired: return [Color.indigo, Color.blue]
        case .other: return [Color.teal, Color.mint]
        }
    }

    // MARK: - Текущие скорости

    private var speedCards: some View {
        HStack(spacing: 10) {
            speedCard(title: "Download", symbol: "arrow.down",
                      value: monitor.downSpeed, color: downColor)
            speedCard(title: "Upload", symbol: "arrow.up",
                      value: monitor.upSpeed, color: upColor)
        }
    }

    private func speedCard(title: String, symbol: String, value: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                Text(title)
            }
            .font(.caption)
            .foregroundStyle(color)
            Text(Fmt.speed(value))
                .font(.system(size: 21, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(color.opacity(0.09))
        )
    }

    // MARK: - График

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $range) {
                ForEach(ChartRange.allCases) { r in
                    Text(r.rawValue).tag(r)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if chartData.isEmpty {
                Text("Collecting data…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Chart(chartData) { p in
                    AreaMark(
                        x: .value("Time", p.time),
                        y: .value("Download", p.rx)
                    )
                    .foregroundStyle(
                        LinearGradient(colors: [downColor.opacity(0.35), downColor.opacity(0.02)],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("Time", p.time),
                        y: .value("Download", p.rx),
                        series: .value("Series", "Download")
                    )
                    .foregroundStyle(downColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.monotone)

                    LineMark(
                        x: .value("Time", p.time),
                        y: .value("Upload", p.tx),
                        series: .value("Series", "Upload")
                    )
                    .foregroundStyle(upColor)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.monotone)
                }
                .chartYAxis {
                    AxisMarks(position: .trailing) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(Fmt.speedCompact(v) + "/s")
                                    .font(.system(size: 9))
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        if xAxisDaily {
                            AxisValueLabel(format: .dateTime.day().month(), centered: false)
                        } else {
                            AxisValueLabel(format: .dateTime.hour().minute(), centered: false)
                        }
                    }
                }
                .frame(height: 120)
            }

            HStack(spacing: 12) {
                legendDot(color: downColor, text: "Download")
                legendDot(color: upColor, text: "Upload")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
        }
    }

    private var chartData: [SpeedSample] {
        switch range {
        case .fiveMin:
            let cutoff = Date().addingTimeInterval(-300)
            return monitor.secondSamples
                .filter { $0.time >= cutoff }
                .map { SpeedSample(time: $0.time, rx: $0.rxRate, tx: $0.txRate, dur: 1) }
        case .hour:
            return Self.aggregate(monitor.secondSamples, bucketSeconds: 30)
        case .day:
            return dayChartData
        case .all:
            return allChartData
        }
    }

    /// Whole tracked period: hourly resolution for short spans, daily after 2 days.
    private var allChartData: [SpeedSample] {
        let all = monitor.allHourBuckets()
        guard let first = all.first?.time else { return [] }
        let now = Date()
        var byHour: [Date: (rx: Double, tx: Double)] = [:]
        for b in all {
            byHour[b.time, default: (0, 0)].rx += b.rx
            byHour[b.time, default: (0, 0)].tx += b.tx
        }
        var out: [SpeedSample] = []
        if now.timeIntervalSince(first) <= 2 * 86400 {
            var t = TrafficMonitor.hourStart(first)
            let nowHour = TrafficMonitor.hourStart(now)
            while t <= nowHour {
                let v = byHour[t] ?? (0, 0)
                let dur = t == nowHour ? max(now.timeIntervalSince(t), 60) : 3600
                out.append(SpeedSample(time: t, rx: v.rx / dur, tx: v.tx / dur, dur: 1))
                t = t.addingTimeInterval(3600)
            }
        } else {
            let cal = Calendar.current
            var byDay: [Date: (rx: Double, tx: Double)] = [:]
            for (h, v) in byHour {
                let d = cal.startOfDay(for: h)
                byDay[d, default: (0, 0)].rx += v.rx
                byDay[d, default: (0, 0)].tx += v.tx
            }
            var t = cal.startOfDay(for: first)
            let today = cal.startOfDay(for: now)
            while t <= today {
                let v = byDay[t] ?? (0, 0)
                let dur = t == today ? max(now.timeIntervalSince(t), 3600) : 86400.0
                out.append(SpeedSample(time: t, rx: v.rx / dur, tx: v.tx / dur, dur: 1))
                t = cal.date(byAdding: .day, value: 1, to: t) ?? t.addingTimeInterval(86400)
            }
        }
        return out
    }

    private var xAxisDaily: Bool {
        guard range == .all, let first = monitor.allHourBuckets().first?.time else { return false }
        return Date().timeIntervalSince(first) > 2 * 86400
    }

    /// Minute-by-minute over the last 24 h with explicit zeros for idle or
    /// offline minutes, so the chart never interpolates phantom traffic.
    private var dayChartData: [SpeedSample] {
        var byMinute: [Date: MinuteBucket] = [:]
        for b in monitor.minuteBuckets { byMinute[b.time] = b }
        let partial = monitor.currentMinutePartial()
        let now = Date()
        var start = TrafficMonitor.minuteStart(now.addingTimeInterval(-86400))
        if let first = monitor.minuteBuckets.first?.time {
            start = max(start, first)
        } else {
            start = partial.start
        }
        var out: [SpeedSample] = []
        out.reserveCapacity(1500)
        var t = start
        while t < partial.start {
            if let b = byMinute[t] {
                out.append(SpeedSample(time: t, rx: b.rx / 60, tx: b.tx / 60, dur: 1))
            } else {
                out.append(SpeedSample(time: t, rx: 0, tx: 0, dur: 1))
            }
            t = t.addingTimeInterval(60)
        }
        if partial.seconds >= 5 {
            out.append(SpeedSample(time: partial.start,
                                   rx: partial.rx / partial.seconds,
                                   tx: partial.tx / partial.seconds, dur: 1))
        }
        return out
    }

    private static func aggregate(_ samples: [SpeedSample], bucketSeconds: TimeInterval) -> [SpeedSample] {
        guard !samples.isEmpty else { return [] }
        var out: [SpeedSample] = []
        var bucketStart = Date(timeIntervalSinceReferenceDate:
            (samples[0].time.timeIntervalSinceReferenceDate / bucketSeconds).rounded(.down) * bucketSeconds)
        var rx = 0.0, tx = 0.0, dur = 0.0
        func flush() {
            if dur > 0 {
                out.append(SpeedSample(time: bucketStart, rx: rx / dur, tx: tx / dur, dur: 1))
            }
        }
        for s in samples {
            let b = Date(timeIntervalSinceReferenceDate:
                (s.time.timeIntervalSinceReferenceDate / bucketSeconds).rounded(.down) * bucketSeconds)
            if b != bucketStart {
                flush()
                bucketStart = b
                rx = 0; tx = 0; dur = 0
            }
            rx += s.rx; tx += s.tx; dur += s.dur
        }
        flush()
        return out
    }

    // MARK: - Итоги

    private var usageGrid: some View {
        let five = monitor.usage(last: 300)
        let hour = monitor.usage(last: 3600)
        let day = monitor.usage(last: 86400)
        let today = monitor.usageToday()
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())],
                         spacing: 10) {
            usageTile(title: "Last 5 min", value: five)
            usageTile(title: "Last hour", value: hour)
            usageTile(title: "Last 24 h", value: day)
            usageTile(title: "Today", value: today)
        }
    }

    private func usageTile(title: String, value: (rx: Double, tx: Double)) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(Fmt.bytes(value.rx + value.tx))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text("↓ \(Fmt.bytes(value.rx))   ↑ \(Fmt.bytes(value.tx))")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    // MARK: - Speed test

    private var speedTestSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "gauge.with.needle")
                    .font(.system(size: 15))
                    .foregroundStyle(tester.isRunning ? Color.orange : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    switch tester.phase {
                    case .idle where tester.lastRun != nil:
                        Text("↓ \(finalMbps(tester.downMbps))   ↑ \(finalMbps(tester.upMbps))")
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                    case .idle:
                        Text("Speed test").font(.callout)
                        Text(meteredConfirm ? "Metered connection — press Run again (high data usage)" : "Measures real link speed (may use 150 MB–2 GB)")
                            .font(.caption2)
                            .foregroundStyle(meteredConfirm ? Color.orange : Color.secondary)
                    case .ping:
                        Text("Measuring latency & jitter…").font(.callout)
                    case .download:
                        Text("Download: \(liveMbps(tester.downMbps))").font(.callout).monospacedDigit()
                    case .upload:
                        Text("Upload: \(liveMbps(tester.upMbps))").font(.callout).monospacedDigit()
                    case .failed:
                        Text("Speed test failed — try again").font(.callout).foregroundStyle(.red)
                    }
                }
                Spacer()
                if tester.isRunning {
                    ProgressView().controlSize(.small)
                }
                Button(tester.isRunning ? "Stop" : "Run") {
                    if tester.isRunning {
                        tester.cancel()
                    } else if monitor.connection.isExpensive && !meteredConfirm {
                        meteredConfirm = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { meteredConfirm = false }
                    } else {
                        meteredConfirm = false
                        tester.start()
                    }
                }
            }
            if tester.phase == .idle, tester.lastRun != nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ping \(ms(tester.pingMs))   ·   Jitter \(ms(tester.jitterMs))")
                    Text("Loaded latency:   ↓ \(ms(tester.loadedDownMs))   ↑ \(ms(tester.loadedUpMs))")
                    Text(speedMetaLine)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    private var speedMetaLine: String {
        var parts: [String] = []
        if let s = tester.serverLocation { parts.append("Server \(s)") }
        if let ip = tester.clientIP { parts.append("IP \(ip)") }
        if tester.dataUsedBytes > 0 { parts.append("used \(Fmt.bytes(tester.dataUsedBytes))") }
        if let t = tester.lastRun { parts.append(Fmt.time(t)) }
        return parts.joined(separator: "  ·  ")
    }

    private func ms(_ v: Double?) -> String {
        guard let v = v else { return "—" }
        return String(format: "%.0f ms", v)
    }

    private func liveMbps(_ v: Double?) -> String {
        guard let v = v else { return "…" }
        return speedMbpsValue(v)
    }

    private func finalMbps(_ v: Double?) -> String {
        guard let v = v else { return "—" }
        return speedMbpsValue(v)
    }

    private func speedMbpsValue(_ v: Double) -> String {
        v >= 100 ? String(format: "%.0f Mbps", v) : String(format: "%.1f Mbps", v)
    }

    // MARK: - Подвал

    private var footer: some View {
        HStack {
            if !monitor.connection.interfaceName.isEmpty {
                Text("Interface \(monitor.connection.interfaceName)")
            }
            Spacer()
            Text("Stats since \(Fmt.sinceLabel(monitor.trackingSince))")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
}

struct NetPulseSettings: View {
    @ObservedObject private var watch = WiFiWatch.shared
    @ObservedObject private var monitor = TrafficMonitor.shared
    @ViewState private var login = SMAppService.mainApp.status
    @ViewState private var loginError = false

    private func setLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        loginError = false
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch { loginError = true }
        login = service.status
    }

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { login == .enabled }, set: setLogin))
                    .disabled(login == .requiresApproval)
                if login == .requiresApproval || loginError {
                    Text("Check the NetPulse entry in System Settings.")
                        .foregroundStyle(.secondary)
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            Section("Home Wi-Fi") {
                Toggle("Automatically switch to 6 or 5 GHz", isOn: $watch.automatic)
                Text("After a minute on 2.4 GHz, NetPulse looks for a faster band. Wi-Fi may briefly disconnect.")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Show Wi-Fi alerts", isOn: $watch.alerts)
                if !monitor.locationAuthorized {
                    Button("Allow Location to identify home Wi-Fi") {
                        monitor.requestOrOpenLocationSettings()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .frame(width: 440, height: 360)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = SMAppService.mainApp.status
        }
    }
}

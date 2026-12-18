import SwiftUI
import Charts
import AppKit
import Combine
import UniformTypeIdentifiers

struct NetShare: Identifiable {
    var name: String
    var total: Double
    var id: String { name }
}

struct DayStat: Identifiable {
    var day: Date
    var rx: Double
    var tx: Double
    var peakHour: Date?
    var peakBytes: Double
    var networks: [NetShare]
    var total: Double { rx + tx }
    var id: Date { day }
}

struct StatsView: View {
    @ViewState private var allBuckets: [NetBucket] = []
    @ViewState private var trackingSince: Date = TrafficMonitor.shared.trackingSince
    @ViewState private var selectedDay: Date?
    @ViewState private var section = 0   // 0 = traffic, 1 = speed tests
    private let refreshTimer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    private let downColor = Color.blue
    private let upColor = Color.green

    var body: some View {
        // Everything below is derived from ONE snapshot per render (refreshed every 10s,
        // not every 1s tick, to avoid recomputing 400 days of buckets continuously).
        let all = allBuckets
        let stats = Self.dayStats(from: all)

        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $section) {
                Text("Traffic").tag(0)
                Text("Speed tests").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)

            if section == 1 {
                SpeedTestStatsView()
            } else {
                if stats.isEmpty {
                    emptyState
                } else {
                    allTimeHeader(stats)
                    Divider()
                    overviewChart(stats)
                    Divider()
                    HStack(alignment: .top, spacing: 14) {
                        dayList(stats)
                        dayDetail(stats: stats, all: all)
                    }
                }
                HStack {
                    Text("Statistics are collected while NetPulse is running.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("Export CSV…") { exportCSV(stats) }
                        .disabled(stats.isEmpty)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 720, minHeight: 600)
        .onAppear {
            refreshSnapshot()
            if selectedDay == nil { selectedDay = Self.dayStats(from: allBuckets).first?.day }
        }
        .onReceive(refreshTimer) { _ in
            refreshSnapshot()
        }
        .onReceive(NotificationCenter.default.publisher(for: .statsDidReset)) { _ in
            refreshSnapshot()
            selectedDay = nil
        }
    }

    private func refreshSnapshot() {
        allBuckets = TrafficMonitor.shared.allHourBuckets()
        trackingSince = TrafficMonitor.shared.trackingSince
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("No data yet")
                .font(.headline)
            Text("Usage statistics appear after the first minutes of monitoring.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Data (one pass per render)

    private static func dayStats(from all: [NetBucket]) -> [DayStat] {
        let cal = Calendar.current
        var byDay: [Date: [NetBucket]] = [:]
        for h in all {
            byDay[cal.startOfDay(for: h.time), default: []].append(h)
        }
        return byDay.map { day, entries in
            var rx = 0.0, tx = 0.0
            var byHour: [Date: Double] = [:]
            var byNet: [String: Double] = [:]
            for e in entries {
                rx += e.rx
                tx += e.tx
                byHour[e.time, default: 0] += e.rx + e.tx
                byNet[e.network, default: 0] += e.rx + e.tx
            }
            let peak = byHour.max { $0.value < $1.value }
            let nets = byNet.map { NetShare(name: $0.key, total: $0.value) }
                .sorted { $0.total > $1.total }
            return DayStat(day: day, rx: rx, tx: tx,
                           peakHour: peak?.key, peakBytes: peak?.value ?? 0,
                           networks: nets)
        }
        .sorted { $0.day > $1.day }
    }

    // MARK: - All time

    private func allTimeHeader(_ stats: [DayStat]) -> some View {
        var rx = 0.0, tx = 0.0
        var nets: [String: Double] = [:]
        for d in stats {
            rx += d.rx
            tx += d.tx
            for n in d.networks { nets[n.name, default: 0] += n.total }
        }
        let total = rx + tx
        let busiest = stats.max { $0.total < $1.total }
        let topNet = nets.max { $0.value < $1.value }
        let avg = stats.isEmpty ? 0 : total / Double(stats.count)

        return VStack(alignment: .leading, spacing: 6) {
            Text("All time — since \(Fmt.sinceLabel(trackingSince))")
                .font(.headline)
            HStack(spacing: 10) {
                statTile(title: "Total",
                         value: Fmt.bytes(total),
                         sub: "↓ \(Fmt.bytes(rx))   ↑ \(Fmt.bytes(tx))")
                statTile(title: "Average per day",
                         value: Fmt.bytes(avg),
                         sub: stats.count == 1 ? "1 day tracked" : "\(stats.count) days tracked")
                statTile(title: "Busiest day",
                         value: busiest.map { Self.dayTitle($0.day) } ?? "—",
                         sub: busiest.map { Fmt.bytes($0.total) } ?? "")
                statTile(title: "Top network",
                         value: topNet?.key ?? "—",
                         sub: topNet.map { Fmt.bytes($0.value) } ?? "")
            }
        }
    }

    private func statTile(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(sub.isEmpty ? " " : sub)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    // MARK: - Last 30 days chart

    private func overviewChart(_ stats: [DayStat]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Daily usage — last 30 days")
                .font(.headline)
            Chart(Array(stats.prefix(30))) { d in
                BarMark(x: .value("Day", d.day, unit: .day),
                        y: .value("Download", d.rx))
                    .foregroundStyle(downColor.opacity(0.85))
                BarMark(x: .value("Day", d.day, unit: .day),
                        y: .value("Upload", d.tx))
                    .foregroundStyle(upColor.opacity(0.85))
            }
            .chartYAxis {
                AxisMarks(position: .trailing) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(Fmt.bytesCompact(v)).font(.system(size: 9))
                        }
                    }
                }
            }
            .frame(height: 140)
            HStack(spacing: 12) {
                HStack(spacing: 4) { Circle().fill(downColor).frame(width: 6, height: 6); Text("Download") }
                HStack(spacing: 4) { Circle().fill(upColor).frame(width: 6, height: 6); Text("Upload") }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Day list

    private func dayList(_ stats: [DayStat]) -> some View {
        List(selection: $selectedDay) {
            ForEach(stats) { d in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.dayTitle(d.day)).font(.body.weight(.medium))
                        Text("↓ \(Fmt.bytes(d.rx))  ↑ \(Fmt.bytes(d.tx))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let main = d.networks.first {
                            Text(d.networks.count > 1 ? "\(main.name) +\(d.networks.count - 1)" : main.name)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Text(Fmt.bytes(d.total))
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                }
                .tag(d.day)
            }
        }
        .frame(width: 270)
        .frame(maxHeight: .infinity)
    }

    // MARK: - Selected day detail

    @ViewBuilder
    private func dayDetail(stats: [DayStat], all: [NetBucket]) -> some View {
        let day = selectedDay ?? stats.first?.day
        if let day = day, let stat = stats.first(where: { $0.day == day }) {
            let cal = Calendar.current
            let hours = all.filter { cal.startOfDay(for: $0.time) == day }
            VStack(alignment: .leading, spacing: 8) {
                Text(Self.longDayTitle(day)).font(.title3.bold())
                Text("Total \(Fmt.bytes(stat.total))   ·   ↓ \(Fmt.bytes(stat.rx))   ·   ↑ \(Fmt.bytes(stat.tx))")
                    .font(.callout)
                if let ph = stat.peakHour {
                    Label("Peak hour: \(Self.hourRange(ph)) — \(Fmt.bytes(stat.peakBytes))", systemImage: "flame.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(stat.networks.prefix(4)) { n in
                        HStack(spacing: 6) {
                            Image(systemName: "network")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Text(n.name).lineLimit(1)
                            Spacer()
                            Text(Fmt.bytes(n.total)).monospacedDigit()
                        }
                        .font(.callout)
                    }
                    if stat.networks.count > 4 {
                        Text("+ \(stat.networks.count - 4) more")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.045)))
                Chart(hours) { h in
                    BarMark(x: .value("Hour", h.time, unit: .hour),
                            y: .value("Traffic", h.rx + h.tx))
                        .foregroundStyle(by: .value("Network", h.network))
                        .cornerRadius(2)
                }
                .chartXScale(domain: day...Calendar.current.date(byAdding: .day, value: 1, to: day)!)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .hour, count: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour(), centered: false)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(Fmt.bytesCompact(v)).font(.system(size: 9))
                            }
                        }
                    }
                }
                .chartLegend(position: .bottom, spacing: 6)
                .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            Text("Select a day on the left")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Cached locale-aware formatters

    private static let dayTitleFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return f
    }()

    private static let longDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMMyyyy")
        return f
    }()

    private static let hourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("jmm")
        return f
    }()

    private static let csvDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let csvHourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static func dayTitle(_ d: Date) -> String { dayTitleFormatter.string(from: d) }
    private static func longDayTitle(_ d: Date) -> String { longDayFormatter.string(from: d) }

    private static func hourRange(_ h: Date) -> String {
        "\(hourFormatter.string(from: h))–\(hourFormatter.string(from: h.addingTimeInterval(3600)))"
    }

    // MARK: - CSV export

    private func exportCSV(_ stats: [DayStat]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "netpulse-daily.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        let ordered = stats.sorted { $0.day < $1.day }
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            var csv = "date,download_bytes,upload_bytes,total_bytes,peak_hour,peak_hour_bytes,networks\n"
            for d in ordered {
                let peak = d.peakHour.map { Self.csvHourFormatter.string(from: $0) } ?? ""
                let nets = d.networks.map { "\($0.name): \(Int($0.total))" }.joined(separator: "; ")
                let quoted = "\"" + nets.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                csv += "\(Self.csvDateFormatter.string(from: d.day)),\(Int(d.rx)),\(Int(d.tx)),\(Int(d.total)),\(peak),\(Int(d.peakBytes)),\(quoted)\n"
            }
            try? csv.data(using: .utf8)?.write(to: url, options: .atomic)
        }
    }
}

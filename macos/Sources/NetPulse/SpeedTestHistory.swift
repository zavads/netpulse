import Foundation
import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

// MARK: - Model

struct SpeedTestRecord: Codable, Identifiable {
    let date: Date
    let network: String
    let downMbps: Double?
    let upMbps: Double?
    let pingMs: Double?
    let jitterMs: Double?
    let loadedDownMs: Double?
    let loadedUpMs: Double?
    let server: String?
    let ip: String?
    let dataUsed: Double

    var id: Date { date }
}

// MARK: - Store

/// Persists every completed speed test to Application Support/NetPulse/speedtests.json.
final class SpeedTestHistory: ObservableObject {
    static let shared = SpeedTestHistory()

    @Published private(set) var records: [SpeedTestRecord] = []

    private static let maxRecords = 1000
    private let saveQueue = DispatchQueue(label: "netpulse.sthistory", qos: .utility)

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NetPulse", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("speedtests.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .secondsSince1970
            records = (try? dec.decode([SpeedTestRecord].self, from: data)) ?? []
        }
    }

    func add(_ r: SpeedTestRecord) {
        records.append(r)
        if records.count > Self.maxRecords {
            records.removeFirst(records.count - Self.maxRecords)
        }
        let snapshot = records
        saveQueue.async {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .secondsSince1970
            if let data = try? enc.encode(snapshot) {
                try? data.write(to: Self.fileURL, options: .atomic)
            }
        }
    }
}

// MARK: - View (a tab inside the Statistics window)

struct SpeedTestStatsView: View {
    @ObservedObject private var history = SpeedTestHistory.shared

    private let downColor = Color.blue
    private let upColor = Color.green

    var body: some View {
        let recs = history.records
        VStack(alignment: .leading, spacing: 12) {
            if recs.isEmpty {
                emptyState
            } else {
                header(recs)
                Divider()
                chart(recs)
                Divider()
                table(recs)
            }
            HStack {
                Text("Run tests from the NetPulse popover — every result is saved here.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Export CSV…") { exportCSV(recs) }
                    .disabled(recs.isEmpty)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "gauge.with.needle")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("No speed tests yet")
                .font(.headline)
            Text("Run a speed test from the NetPulse popover — results will be collected here.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Header tiles

    private func header(_ recs: [SpeedTestRecord]) -> some View {
        let downs = recs.compactMap(\.downMbps)
        let ups = recs.compactMap(\.upMbps)
        let pings = recs.compactMap(\.pingMs)
        let bestDown = downs.max()
        let bestUp = ups.max()
        let avgDown = downs.isEmpty ? nil : downs.reduce(0, +) / Double(downs.count)
        let avgUp = ups.isEmpty ? nil : ups.reduce(0, +) / Double(ups.count)
        let avgPing = pings.isEmpty ? nil : pings.reduce(0, +) / Double(pings.count)
        let bestPing = pings.min()

        return HStack(spacing: 10) {
            tile(title: "Tests",
                 value: "\(recs.count)",
                 sub: recs.last.map { "last \(Fmt.sinceLabel($0.date))" } ?? "")
            tile(title: "Best speed",
                 value: "↓ \(mbps(bestDown))",
                 sub: "↑ \(mbps(bestUp))")
            tile(title: "Average speed",
                 value: "↓ \(mbps(avgDown))",
                 sub: "↑ \(mbps(avgUp))")
            tile(title: "Ping",
                 value: ms(bestPing) + " best",
                 sub: ms(avgPing) + " average")
        }
    }

    private func tile(title: String, value: String, sub: String) -> some View {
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

    // MARK: Chart

    private func chart(_ recs: [SpeedTestRecord]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Measured speed over time")
                .font(.headline)
            Chart {
                ForEach(recs) { r in
                    if let d = r.downMbps {
                        LineMark(x: .value("Date", r.date),
                                 y: .value("Mbps", d),
                                 series: .value("Direction", "Download"))
                            .foregroundStyle(downColor)
                        PointMark(x: .value("Date", r.date), y: .value("Mbps", d))
                            .foregroundStyle(downColor)
                            .symbolSize(24)
                    }
                    if let u = r.upMbps {
                        LineMark(x: .value("Date", r.date),
                                 y: .value("Mbps", u),
                                 series: .value("Direction", "Upload"))
                            .foregroundStyle(upColor)
                        PointMark(x: .value("Date", r.date), y: .value("Mbps", u))
                            .foregroundStyle(upColor)
                            .symbolSize(24)
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text("\(Int(v))").font(.system(size: 9))
                        }
                    }
                }
            }
            .frame(height: 150)
            HStack(spacing: 12) {
                HStack(spacing: 4) { Circle().fill(downColor).frame(width: 6, height: 6); Text("Download, Mbps") }
                HStack(spacing: 4) { Circle().fill(upColor).frame(width: 6, height: 6); Text("Upload, Mbps") }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Table

    private func table(_ recs: [SpeedTestRecord]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Date").frame(width: 130, alignment: .leading)
                Text("Network").frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                Text("↓ Mbps").frame(width: 70, alignment: .trailing)
                Text("↑ Mbps").frame(width: 70, alignment: .trailing)
                Text("Ping").frame(width: 60, alignment: .trailing)
                Text("Jitter").frame(width: 60, alignment: .trailing)
                Text("Loaded ↓/↑").frame(width: 100, alignment: .trailing)
                Text("Server").frame(width: 110, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(recs.reversed()) { r in
                        HStack {
                            Text(Self.rowDate.string(from: r.date))
                                .frame(width: 130, alignment: .leading)
                            Text(r.network.isEmpty ? "—" : r.network)
                                .lineLimit(1)
                                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                            Text(mbpsShort(r.downMbps)).frame(width: 70, alignment: .trailing)
                            Text(mbpsShort(r.upMbps)).frame(width: 70, alignment: .trailing)
                            Text(ms(r.pingMs)).frame(width: 60, alignment: .trailing)
                            Text(ms(r.jitterMs)).frame(width: 60, alignment: .trailing)
                            Text("\(ms(r.loadedDownMs)) / \(ms(r.loadedUpMs))")
                                .frame(width: 100, alignment: .trailing)
                            Text(r.server ?? "—")
                                .lineLimit(1)
                                .frame(width: 110, alignment: .trailing)
                        }
                        .font(.callout)
                        .monospacedDigit()
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .background(rowBG(r))
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func rowBG(_ r: SpeedTestRecord) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Color.primary.opacity(rowIndexIsEven(r) ? 0.03 : 0))
    }

    private func rowIndexIsEven(_ r: SpeedTestRecord) -> Bool {
        guard let idx = history.records.firstIndex(where: { $0.date == r.date }) else { return false }
        return (history.records.count - 1 - idx) % 2 == 0
    }

    // MARK: Formatting

    private func mbps(_ v: Double?) -> String {
        guard let v = v else { return "—" }
        return v >= 100 ? String(format: "%.0f Mbps", v) : String(format: "%.1f Mbps", v)
    }

    private func mbpsShort(_ v: Double?) -> String {
        guard let v = v else { return "—" }
        return v >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v)
    }

    private func ms(_ v: Double?) -> String {
        guard let v = v else { return "—" }
        return String(format: "%.0f ms", v)
    }

    private static let rowDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("dMMMjmm")
        return f
    }()

    private static let csvDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    // MARK: CSV

    private func exportCSV(_ recs: [SpeedTestRecord]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "netpulse-speedtests.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            func n(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "" }
            func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            var csv = "date,network,down_mbps,up_mbps,ping_ms,jitter_ms,loaded_down_ms,loaded_up_ms,server,ip,data_bytes\n"
            for r in recs {
                csv += [Self.csvDate.string(from: r.date), q(r.network),
                        n(r.downMbps), n(r.upMbps), n(r.pingMs), n(r.jitterMs),
                        n(r.loadedDownMs), n(r.loadedUpMs),
                        q(r.server ?? ""), q(r.ip ?? ""),
                        String(Int(r.dataUsed))].joined(separator: ",") + "\n"
            }
            try? csv.data(using: .utf8)?.write(to: url, options: .atomic)
        }
    }
}

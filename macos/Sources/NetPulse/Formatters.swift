import Foundation

enum Fmt {
    private static let K = 1024.0
    private static let M = 1024.0 * 1024.0
    private static let G = 1024.0 * 1024.0 * 1024.0

    // Cached formatters — DateFormatter construction is expensive.
    private static let hhmm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("HHmm")
        return f
    }()

    private static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.setLocalizedDateFormatFromTemplate("dMMMyyyy")
        return f
    }()

    /// "1.24 MB/s", "312 KB/s", "0 B/s"
    static func speed(_ bytesPerSec: Double) -> String {
        let (value, unit) = scaled(bytesPerSec)
        return "\(value) \(unit)/s"
    }

    /// Ultra-compact for the menu bar, at most 4 characters: "12K", "1.2M", "999M", "10G"
    static func speedCompact(_ bytesPerSec: Double) -> String {
        let b = max(0, bytesPerSec)
        switch b {
        case ..<K: return "0K"
        case ..<(999.5 * K): return String(format: "%.0fK", b / K)
        case ..<(10 * M): return trimZero(String(format: "%.1f", b / M)) + "M"
        case ..<(999.5 * M): return String(format: "%.0fM", b / M)
        case ..<(10 * G): return trimZero(String(format: "%.1f", b / G)) + "G"
        default: return String(format: "%.0fG", b / G)
        }
    }

    /// Compact byte totals for chart axes: "12 KB", "1.2 MB", "999 MB", "10 GB"
    static func bytesCompact(_ bytes: Double) -> String {
        let b = max(0, bytes)
        switch b {
        case ..<K: return String(format: "%.0f B", b)
        case ..<(999.5 * K): return String(format: "%.0f KB", b / K)
        case ..<(10 * M): return trimZero(String(format: "%.1f", b / M)) + " MB"
        case ..<(999.5 * M): return String(format: "%.0f MB", b / M)
        case ..<(10 * G): return trimZero(String(format: "%.1f", b / G)) + " GB"
        default: return String(format: "%.0f GB", b / G)
        }
    }

    /// "348 MB", "1.72 GB"
    static func bytes(_ bytes: Double) -> String {
        let (value, unit) = scaled(bytes)
        return "\(value) \(unit)"
    }

    /// Thresholds are aligned with each branch's rounding precision so values
    /// just below a boundary never print as "1024 KB"-style artifacts.
    private static func scaled(_ b: Double) -> (String, String) {
        let b = max(0, b)
        switch b {
        case ..<1023.5:
            return (String(format: "%.0f", b), "B")
        case ..<(1023.5 * K):
            return (String(format: "%.0f", b / K), "KB")
        case ..<(1023.5 * M):
            let m = b / M
            if m < 9.95 {
                return (trimZero(String(format: "%.1f", m)), "MB")
            }
            return (String(format: "%.0f", m), "MB")
        default:
            let g = b / G
            if g < 9.995 {
                return (trimZero(String(format: "%.2f", g)), "GB")
            }
            return (trimZero(String(format: "%.1f", g)), "GB")
        }
    }

    private static func trimZero(_ s: String) -> String {
        var s = s
        while s.contains("."), s.hasSuffix("0") || s.hasSuffix(".") {
            let last = s.removeLast()
            if last == "." { break }
        }
        return s
    }

    /// "14:32" (locale-aware time)
    static func time(_ date: Date) -> String {
        hhmm.string(from: date)
    }

    /// For "Stats since …": time if today, otherwise a date.
    static func sinceLabel(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return hhmm.string(from: date)
        }
        return shortDate.string(from: date)
    }
}

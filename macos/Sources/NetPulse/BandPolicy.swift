import Foundation

enum RadioBand: String {
    case low = "2.4", five = "5", six = "6"
    var label: String { rawValue + " GHz" }
}

struct BandPolicy {
    private var since: Date?
    private var warned = false
    private var attempted = false
    private var lastSeen: Date?
    var lastAttempt: Date?

    mutating func observe(home: Bool, band: RadioBand?, enabled: Bool, now: Date) -> (warn: Bool, retry: Bool) {
        defer { lastSeen = now }
        if !home || band != .low || lastSeen.map({ now.timeIntervalSince($0) > 45 }) == true {
            since = nil
            warned = false
            attempted = false
        }
        guard home, band == .low else { return (false,false) }
        if since == nil { since = now }
        guard let since, now.timeIntervalSince(since) >= 60 else { return (false,false) }
        let warn = !warned
        warned = true
        let retry = enabled && !attempted && (lastAttempt.map { now.timeIntervalSince($0) >= 1800 } ?? true)
        if retry {
            lastAttempt = now
            attempted = true
        }
        return (warn,retry)
    }

    static func preferred(_ choices: [(RadioBand, Int)], target: RadioBand?) -> Int? {
        let allowed: [RadioBand] = target.map { [$0] } ?? [.six, .five]
        for band in allowed {
            if let index = choices.indices.filter({
                choices[$0].0 == band && (-72 ... -1).contains(choices[$0].1)
            }).max(by: { choices[$0].1 < choices[$1].1 }) { return index }
        }
        return nil
    }
}

extension BandPolicy {
    static func canRecover(home: Bool, band: RadioBand?, enabled: Bool,
                           restricted: Bool, testing: Bool, traffic: Double) -> Bool {
        home && band == .low && enabled && !restricted && !testing && traffic < 128 * 1024
    }
}

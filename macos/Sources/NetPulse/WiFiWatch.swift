import SwiftUI
import CoreWLAN
import UserNotifications

struct RadioLink: Equatable {
    var ssid: String?
    var band: RadioBand?
    var channel: Int
    var rate: Int

    static func bandOf(_ channel: CWChannel) -> RadioBand? {
        switch channel.channelBand {
        case .band2GHz: return .low
        case .band5GHz: return .five
        case .band6GHz: return .six
        default: return nil
        }
    }

    static func read(_ name: String, readSSID: Bool = true) -> RadioLink? {
        guard let wifi = CWWiFiClient.shared().interface(withName: name),
              let ch = wifi.wlanChannel(), ch.channelNumber > 0 else { return nil }
        return RadioLink(ssid: readSSID ? wifi.ssid() : nil, band: bandOf(ch), channel: ch.channelNumber,
                         rate: Int(wifi.transmitRate()))
    }

    var summary: String {
        let speed = rate > 0 ? "  ·  \(rate) Mbps PHY" : ""
        return "\(band?.label ?? "Wi-Fi")  ·  Ch \(channel)" + speed
    }
}

final class WiFiWatch: ObservableObject {
    static let shared = WiFiWatch()
    @Published private(set) var link: RadioLink?
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var notificationsBlocked = false
    @Published var automatic = UserDefaults.standard.object(forKey: "wifi.auto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "wifi.auto") }
    }
    @Published var alerts = UserDefaults.standard.object(forKey: "wifi.alerts") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(alerts, forKey: "wifi.alerts")
            if alerts { requestAlerts() }
        }
    }
    private let queue = DispatchQueue(label: "netpulse.wifi", qos: .utility)
    private var policy = BandPolicy(lastAttempt: UserDefaults.standard.object(forKey: "wifi.lastRecovery") as? Date)
    private var timer: Timer?
    private var reading = false
    private let home: String = {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/NetPulse/home-ssid.txt")
        return (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .newlines) ?? ""
    }()
    var configured: Bool { !home.isEmpty }
    var isHome: Bool { TrafficMonitor.shared.locationAuthorized && !home.isEmpty && link?.ssid == home && TrafficMonitor.shared.connection.kind == .wifi }
    var warning: Bool { isHome && link?.band == .low }

    func start() {
        if alerts { requestAlerts() }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 2
        refresh()
    }

    private func requestAlerts() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            DispatchQueue.main.async { self.notificationsBlocked = !allowed }
        }
    }

    private func notify(_ body: String) {
        guard alerts else { return }
        let content = UNMutableNotificationContent()
        content.title = "NetPulse · Home Wi-Fi"
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "home-band", content: content, trigger: nil))
    }

    private func canRecover(_ name: String, _ value: RadioLink?) -> Bool {
        let monitor = TrafficMonitor.shared
        let info = monitor.connection
        return BandPolicy.canRecover(
            home: monitor.locationAuthorized && !home.isEmpty && value?.ssid == home && info.kind == .wifi && info.interfaceName == name,
            band: value?.band, enabled: automatic, restricted: info.isExpensive || info.isConstrained,
            testing: SpeedTester.shared.isRunning, traffic: monitor.downSpeed + monitor.upSpeed)
    }

    func refresh() {
        guard !reading, !busy else { return }
        let info = TrafficMonitor.shared.connection
        let authorized = TrafficMonitor.shared.locationAuthorized
        reading = true
        queue.async {
            // Show a secondary Wi-Fi link on Ethernet without enabling band changes.
            let name = info.kind == .wifi ? info.interfaceName :
                CWWiFiClient.shared().interface()?.interfaceName
            let value = name.flatMap { RadioLink.read($0, readSSID: authorized && info.kind == .wifi) }
            DispatchQueue.main.async {
                self.reading = false
                guard !self.busy else { return }
                guard info == TrafficMonitor.shared.connection,
                      authorized == TrafficMonitor.shared.locationAuthorized else {
                    self.refresh()
                    return
                }
                if value?.ssid != self.link?.ssid || value?.band != self.link?.band { self.message = "" }
                self.link = value
                let action = self.policy.observe(home: self.isHome, band: value?.band,
                    enabled: self.canRecover(info.interfaceName, value), now: Date())
                if action.warn {
                    self.notify("2.4 GHz on channel \(value?.channel ?? 0) may limit your speed. " +
                        (action.retry ? "Looking for 6 or 5 GHz." : "You can switch bands in NetPulse."))
                }
                if action.retry { self.switchBand(nil) }
            }
        }
    }

    func switchBand(_ target: RadioBand?) {
        guard isHome, !busy, let original = link, let current = original.band,
              target != current, target != nil || current == .low else { return }
        let name = TrafficMonitor.shared.connection.interfaceName
        let ssid = home
        busy = true
        message = "Looking for a suitable access point…"
        policy.lastAttempt = Date()
        UserDefaults.standard.set(policy.lastAttempt, forKey: "wifi.lastRecovery")
        queue.async {
            let result = Self.join(name: name, ssid: ssid, current: current, target: target)
            let after = Self.waitForLink(name)
            DispatchQueue.main.async {
                if target == nil && self.canRecover(name, after) {
                    self.message = "Reconnecting Wi-Fi in 10 seconds. Turn off Auto to cancel."
                    self.notify(self.message)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                        self.recover(name)
                    }
                } else {
                    self.finish(after, result, automatic: target == nil)
                }
            }
        }
    }

    private func finish(_ value: RadioLink?, _ result: String, automatic: Bool) {
        busy = false
        link = value
        message = result
        if automatic && value?.ssid == home, let band = value?.band {
            if band != .low { message = "Connected · " + (value?.summary ?? band.label) }
            notify(message)
        }
        refresh()
    }

    private static func waitForLink(_ name: String) -> RadioLink? {
        for _ in 0..<15 {
            if let value = RadioLink.read(name), value.ssid != nil && value.band != nil { return value }
            Thread.sleep(forTimeInterval: 1)
        }
        return RadioLink.read(name)
    }

    private func recover(_ name: String) {
        queue.async {
            let before = RadioLink.read(name)
            DispatchQueue.main.async {
                guard self.canRecover(name, before) else {
                    self.finish(before, "Reconnection canceled.", automatic: true)
                    return
                }
                self.message = "Reconnecting Wi-Fi…"
                self.queue.async {
                    let ok = Self.restartRadio(name, home: self.home)
                    let after = Self.waitForLink(name)
                    DispatchQueue.main.async {
                        self.finish(after, ok ? "Still on 2.4 GHz after reconnecting." :
                            "Could not reconnect to Wi-Fi. Check your connection.", automatic: true)
                    }
                }
            }
        }
    }

    // A separate child restores power even if the menu app exits during the pause.
    private static func restartRadio(_ name: String, home: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", """
            trap '/usr/sbin/networksetup -setairportpower "$1" on' EXIT
            trap 'exit 1' HUP INT TERM
            /usr/sbin/networksetup -setairportpower "$1" off || exit 1
            /bin/sleep 2
            /usr/sbin/networksetup -setairportpower "$1" on || exit 1
            trap - EXIT
            """, "netpulse", name]
        guard name.range(of: "^en[0-9]+$", options: .regularExpression) != nil,
              let live = RadioLink.read(name), live.ssid == home, live.band == .low,
              UserDefaults.standard.object(forKey: "wifi.auto") as? Bool != false else { return false }
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch { return false }
    }

    private static func join(name: String, ssid: String, current: RadioBand, target: RadioBand?) -> String {
        guard let wifi = CWWiFiClient.shared().interface(withName: name),
              wifi.ssid() == ssid, let ch = wifi.wlanChannel(), RadioLink.bandOf(ch) == current
        else { return "Connection changed. Switch canceled." }
        do {
            let networks = try wifi.scanForNetworks(withSSID: Data(ssid.utf8))
            let candidates = networks.compactMap { network -> (CWNetwork, RadioBand, Int)? in
                guard network.ssidData == Data(ssid.utf8),
                      network.supportsSecurity(.wpa3Personal) || network.supportsSecurity(.wpa3Transition) ||
                      network.supportsSecurity(.wpa2Personal),
                      let channel = network.wlanChannel, let band = RadioLink.bandOf(channel)
                else { return nil }
                return (network, band, network.rssiValue)
            }
            guard let index = BandPolicy.preferred(candidates.map { ($0.1, $0.2) }, target: target)
            else { return "No suitable signal found. Staying connected." }
            let chosen = candidates[index]
            guard wifi.ssid() == ssid, let before = wifi.wlanChannel(), RadioLink.bandOf(before) == current
            else { return "Network changed. Switch canceled." }
            try wifi.associate(to: chosen.0, password: nil)
            for _ in 0..<6 {
                if wifi.ssid() == ssid, let actual = wifi.wlanChannel(), RadioLink.bandOf(actual) == chosen.1 {
                    return "Connected · \(chosen.1.label) · channel \(actual.channelNumber)"
                }
                Thread.sleep(forTimeInterval: 1)
            }
            return "macOS did not confirm the switch to \(chosen.1.label)."
        } catch { return "Could not switch bands (\((error as NSError).code)). Check Wi-Fi access." }
    }
}

struct WiFiPanel: View {
    @EnvironmentObject private var monitor: TrafficMonitor
    @ObservedObject private var watch = WiFiWatch.shared
    @ObservedObject private var tester = SpeedTester.shared

    private var status: String? {
        switch monitor.connection.kind {
        case .wired: return "Ethernet is active. Band switching is paused."
        case .wifi: break
        default: return "Band switching requires an active home Wi-Fi connection."
        }
        if !watch.configured { return "Home Wi-Fi has not been configured." }
        if !monitor.locationAuthorized { return "Allow Location access above to identify home Wi-Fi." }
        guard let link = watch.link else { return "Checking the Wi-Fi channel…" }
        if link.ssid == nil || link.ssid == "<redacted>" { return "Wi-Fi network name unavailable." }
        if !watch.isHome { return "Band switching is only available on home Wi-Fi." }
        if watch.warning { return "2.4 GHz may limit your speed." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: watch.warning ? "exclamationmark.triangle.fill" : "wifi")
                    .foregroundStyle(watch.warning ? Color.orange : .blue)
                Text(watch.link?.summary ?? "Wi-Fi · No channel detected")
                    .monospacedDigit().fontWeight(.medium)
                Spacer()
                if watch.busy { ProgressView().controlSize(.small) }
            }
            .help("PHY is the link speed to the access point. Run Speed Test to measure internet speed.")
            HStack {
                Toggle("Auto", isOn: $watch.automatic).toggleStyle(.switch)
                    .help("After a minute on 2.4 GHz, look for 6 or 5 GHz. If needed, briefly turn Wi-Fi off and on.")
                Toggle("Alerts", isOn: $watch.alerts).toggleStyle(.checkbox)
                    .help("Show notifications about your home Wi-Fi band.")
                Spacer()
                ForEach([RadioBand.five, .six], id: \.self) { band in
                    let current = watch.link?.band == band
                    if current {
                        Label(band.label, systemImage: "checkmark")
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 64, height: 20)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                            .accessibilityLabel("Current band: \(band.label)")
                            .help("Already connected to \(band.label)")
                    } else {
                        Button { watch.switchBand(band) } label: {
                            Text(band.label).frame(width: 48)
                        }
                        .frame(width: 64)
                        .disabled(!watch.isHome || watch.busy || tester.isRunning || watch.link?.band == nil)
                        .help("Switch to \(band.label). Wi-Fi may briefly disconnect.")
                    }
                }
            }.controlSize(.small)
            if let status {
                Text(status).foregroundStyle(watch.warning ? Color.orange : Color.secondary)
            }
            if watch.alerts && watch.notificationsBlocked {
                Text("NetPulse notifications are disabled in macOS.").foregroundStyle(.orange)
            }
            if watch.isHome && !watch.message.isEmpty { Text(watch.message).foregroundStyle(.secondary) }
        }
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        .padding(10).background(.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .onAppear { watch.refresh() }
    }
}

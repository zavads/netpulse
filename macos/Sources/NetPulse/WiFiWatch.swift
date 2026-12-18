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

    static func read(_ name: String) -> RadioLink? {
        guard let wifi = CWWiFiClient.shared().interface(withName: name),
              let ch = wifi.wlanChannel(), ch.channelNumber > 0 else { return nil }
        return RadioLink(ssid: wifi.ssid(), band: bandOf(ch), channel: ch.channelNumber,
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
    var isHome: Bool { !home.isEmpty && link?.ssid == home && TrafficMonitor.shared.connection.kind == .wifi }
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
        content.title = "NetPulse · Домашний Wi-Fi"
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "home-band", content: content, trigger: nil))
    }

    private func canRecover(_ name: String, _ value: RadioLink?) -> Bool {
        let monitor = TrafficMonitor.shared
        let info = monitor.connection
        return BandPolicy.canRecover(
            home: !home.isEmpty && value?.ssid == home && info.kind == .wifi && info.interfaceName == name,
            band: value?.band, enabled: automatic, restricted: info.isExpensive || info.isConstrained,
            testing: SpeedTester.shared.isRunning, traffic: monitor.downSpeed + monitor.upSpeed)
    }

    func refresh() {
        guard !reading, !busy else { return }
        let info = TrafficMonitor.shared.connection
        reading = true
        queue.async {
            let value = info.kind == .wifi ? RadioLink.read(info.interfaceName) : nil
            DispatchQueue.main.async {
                self.reading = false
                guard !self.busy, info == TrafficMonitor.shared.connection else { return }
                if value?.ssid != self.link?.ssid || value?.band != self.link?.band { self.message = "" }
                self.link = value
                let action = self.policy.observe(home: self.isHome, band: value?.band,
                    enabled: self.canRecover(info.interfaceName, value), now: Date())
                if action.warn {
                    self.notify("2,4 ГГц, канал \(value?.channel ?? 0). Диапазон может ограничивать скорость. " +
                        (action.retry ? "Ищу 6 или 5 ГГц." : "Можно переключиться в NetPulse."))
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
        message = "Ищу подходящую точку доступа…"
        policy.lastAttempt = Date()
        UserDefaults.standard.set(policy.lastAttempt, forKey: "wifi.lastRecovery")
        queue.async {
            let result = Self.join(name: name, ssid: ssid, current: current, target: target)
            let after = Self.waitForLink(name)
            DispatchQueue.main.async {
                if target == nil && self.canRecover(name, after) {
                    self.message = "Через 10 с переподключу Wi-Fi. Для отмены выключите «Авто»."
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
            if band != .low { message = "Подключено · " + (value?.summary ?? band.label) }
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
                    self.finish(before, "Переподключение отменено.", automatic: true)
                    return
                }
                self.message = "Переподключаю Wi-Fi…"
                self.queue.async {
                    let ok = Self.restartRadio(name, home: self.home)
                    let after = Self.waitForLink(name)
                    DispatchQueue.main.async {
                        self.finish(after, ok ? "После переподключения остались 2,4 ГГц." :
                            "Не удалось переподключить Wi-Fi. Проверьте соединение.", automatic: true)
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
        else { return "Подключение изменилось. Попытка отменена." }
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
            else { return "Нет подходящей точки с устойчивым сигналом. Связь сохранена." }
            let chosen = candidates[index]
            guard wifi.ssid() == ssid, let before = wifi.wlanChannel(), RadioLink.bandOf(before) == current
            else { return "Сеть уже изменилась. Попытка отменена." }
            try wifi.associate(to: chosen.0, password: nil)
            for _ in 0..<6 {
                if wifi.ssid() == ssid, let actual = wifi.wlanChannel(), RadioLink.bandOf(actual) == chosen.1 {
                    return "Подключено · \(chosen.1.label) · канал \(actual.channelNumber)"
                }
                Thread.sleep(forTimeInterval: 1)
            }
            return "macOS не подтвердила переход на \(chosen.1.label)."
        } catch { return "Не удалось сменить диапазон (\((error as NSError).code)). Проверьте доступ к Wi-Fi." }
    }
}

struct WiFiPanel: View {
    @ObservedObject var watch = WiFiWatch.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let link = watch.link {
                HStack {
                    Image(systemName: watch.warning ? "exclamationmark.triangle.fill" : "wifi")
                        .foregroundStyle(watch.warning ? Color.orange : .blue)
                    Text(link.summary).monospacedDigit().fontWeight(.medium)
                    Spacer()
                    if watch.busy { ProgressView().controlSize(.small) }
                }
                .help("PHY — скорость радиосвязи с точкой доступа. Для проверки интернета запустите Speed Test.")
                if link.ssid == nil || link.ssid == "<redacted>" {
                    Text("Разрешите NetPulse геолокацию для распознавания домашней сети.").foregroundStyle(.secondary)
                } else if watch.isHome {
                    HStack {
                        Toggle("Авто", isOn: $watch.automatic).toggleStyle(.switch)
                            .help("Через минуту на 2,4 ГГц искать 6 или 5 ГГц. При неудаче выключить и включить Wi-Fi. Связь ненадолго прервётся.")
                        Toggle("Оповещения", isOn: $watch.alerts).toggleStyle(.checkbox)
                        Spacer()
                        Menu("Перейти") {
                            ForEach([RadioBand.six, .five], id: \.self) { band in
                                Button(band.label) { watch.switchBand(band) }.disabled(link.band == band)
                            }
                        }.fixedSize().disabled(watch.busy || SpeedTester.shared.isRunning || link.band == nil)
                        .help("Попробовать сменить диапазон домашней сети. Связь может ненадолго прерваться.")
                    }.controlSize(.small)
                    if watch.warning {
                        Text("2,4 ГГц может ограничивать скорость").foregroundStyle(.orange)
                    }
                    if watch.alerts && watch.notificationsBlocked {
                        Text("Уведомления NetPulse отключены в macOS").foregroundStyle(.orange)
                    }
                    if !watch.message.isEmpty { Text(watch.message).foregroundStyle(.secondary) }
                }
            } else { Text("Проверяю канал Wi-Fi…").foregroundStyle(.secondary) }
        }
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        .padding(10).background(.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .onAppear { watch.refresh() }
    }
}

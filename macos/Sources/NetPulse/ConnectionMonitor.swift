import Foundation
import Network
import CoreWLAN
import CoreLocation
import SystemConfiguration
import AppKit

struct ConnectionInfo: Equatable {
    enum Kind: Equatable {
        case wifi
        case wired
        case cellular
        case iphoneUSB
        case other
        case offline
    }

    var kind: Kind = .offline
    /// Display name: network SSID, "iPhone USB", "Ethernet", etc.
    var name: String = "No connection"
    var interfaceName: String = ""
    /// Local IP address on the active interface.
    var localIP: String = ""
    /// Default gateway (router) address.
    var routerIP: String = ""
    /// true when sharing from a phone (personal hotspot) or other "expensive" links
    var isExpensive: Bool = false
    /// true when Low Data Mode is enabled
    var isConstrained: Bool = false

    var symbolName: String {
        switch kind {
        case .wifi: return isExpensive ? "personalhotspot" : "wifi"
        case .wired: return "cable.connector"
        case .cellular: return "antenna.radiowaves.left.and.right"
        case .iphoneUSB: return "iphone"
        case .other: return "network"
        case .offline: return "wifi.slash"
        }
    }

    var kindTitle: String {
        switch kind {
        case .wifi: return isExpensive ? "Hotspot (Wi-Fi)" : "Wi-Fi"
        case .wired: return "LAN"
        case .cellular: return "Cellular"
        case .iphoneUSB: return "USB tethering"
        case .other: return "Network"
        case .offline: return "Offline"
        }
    }

    /// "IP 192.168.8.147 · Router 192.168.8.1" (empty when unknown)
    var addressLine: String {
        var parts: [String] = []
        if !localIP.isEmpty { parts.append("IP \(localIP)") }
        if !routerIP.isEmpty { parts.append("Router \(routerIP)") }
        return parts.joined(separator: "  ·  ")
    }

    /// Label used to attribute traffic history to a network:
    /// "Wi-Fi · SSID", "LAN · adapter", "iPhone USB", "Cellular".
    var trafficLabel: String {
        switch kind {
        case .wifi:
            let prefix = isExpensive ? "Hotspot" : "Wi-Fi"
            return (name.isEmpty || name == "Wi-Fi") ? prefix : "\(prefix) · \(name)"
        case .wired:
            return (name.isEmpty || name == "Ethernet") ? "LAN" : "LAN · \(name)"
        case .cellular:
            return (name.isEmpty || name == "Cellular") ? "Cellular" : "Cellular · \(name)"
        case .iphoneUSB:
            return name.isEmpty ? "iPhone USB" : name
        case .other:
            return name.isEmpty ? "Network" : name
        case .offline:
            return "Unknown"
        }
    }
}

/// Watches the active network path via NWPathMonitor, enriched with
/// CoreWLAN (SSID) and SystemConfiguration (adapter names, IP, router).
final class ConnectionMonitor: NSObject, CLLocationManagerDelegate {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "netpulse.path")
    private var mayReadSSID = false // Access only on the path monitor queue.
    private var locationManager: CLLocationManager?
    /// Touched only on `queue`.
    private var hasReceivedPathUpdate = false
    var onChange: ((ConnectionInfo) -> Void)?
    var onLocationAuthChange: ((Bool) -> Void)?

    private static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        status == .authorizedAlways || status == .authorized
    }

    func start() {
        // macOS reveals the Wi-Fi SSID only to apps with Location permission.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let lm = CLLocationManager()
            lm.delegate = self
            self.locationManager = lm
            // Only a user click may trigger a system permission prompt.
            self.locationManagerDidChangeAuthorization(lm)
        }
        monitor.pathUpdateHandler = { [weak self] path in
            self?.hasReceivedPathUpdate = true
            guard let self else { return }
            let info = Self.info(from: path, readSSID: self.mayReadSSID)
            DispatchQueue.main.async {
                self.onChange?(info)
            }
        }
        monitor.start(queue: queue)
    }

    /// Re-evaluate the current path (e.g. after Location permission is granted).
    /// Runs on the monitor queue so it is ordered with path updates and is a
    /// no-op before the first real path arrives (currentPath is meaningless then).
    func refresh() {
        queue.async { [weak self] in
            guard let self = self, self.hasReceivedPathUpdate else { return }
            let info = Self.info(from: self.monitor.currentPath, readSSID: self.mayReadSSID)
            DispatchQueue.main.async {
                self.onChange?(info)
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let ok = Self.isAuthorized(manager.authorizationStatus)
        queue.async { [weak self] in self?.mayReadSSID = ok }
        DispatchQueue.main.async { [weak self] in
            self?.onLocationAuthChange?(ok)
        }
        refresh()
    }

    func requestOrOpenLocationSettings() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let lm = self.locationManager ?? CLLocationManager()
            if lm.authorizationStatus == .notDetermined {
                NSApp.activate(ignoringOtherApps: true)
                lm.requestWhenInUseAuthorization()
            } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func stop() {
        monitor.cancel()
    }

    private static func info(from path: NWPath, readSSID: Bool) -> ConnectionInfo {
        var info = ConnectionInfo()
        guard path.status == .satisfied else {
            return info
        }
        info.isExpensive = path.isExpensive
        info.isConstrained = path.isConstrained

        let iface = path.availableInterfaces.first
        info.interfaceName = iface?.name ?? ""
        let displayName = hardwareDisplayName(bsdName: info.interfaceName)

        // Classify by the SAME interface the details come from, so name, IP
        // and traffic label never describe different adapters.
        let usesWifi = iface.map { $0.type == .wifi } ?? path.usesInterfaceType(.wifi)
        let usesCellular = iface.map { $0.type == .cellular } ?? path.usesInterfaceType(.cellular)
        let usesWired = iface.map { $0.type == .wiredEthernet } ?? path.usesInterfaceType(.wiredEthernet)

        if usesWifi {
            info.kind = .wifi
            info.name = (readSSID ? wifiSSID(interface: info.interfaceName) : nil) ?? displayName ?? "Wi-Fi"
        } else if usesCellular {
            info.kind = .cellular
            info.name = displayName ?? "Cellular"
        } else if usesWired {
            if let dn = displayName, dn.localizedCaseInsensitiveContains("iphone") {
                info.kind = .iphoneUSB
                info.name = dn
                info.isExpensive = true
            } else {
                info.kind = .wired
                info.name = displayName ?? "Ethernet"
            }
        } else {
            info.kind = .other
            info.name = displayName ?? "Network"
        }

        let (ip, router) = ipInfo(interface: info.interfaceName)
        info.localIP = ip
        info.routerIP = router
        return info
    }

    /// Current Wi-Fi SSID. On newer macOS this may require Location
    /// permission — then it returns nil and we just show "Wi-Fi".
    private static func wifiSSID(interface name: String) -> String? {
        let client = CWWiFiClient.shared()
        let iface = name.isEmpty ? client.interface() : client.interface(withName: name)
        if let ssid = iface?.ssid(), !ssid.isEmpty {
            return ssid
        }
        return nil
    }

    /// Localized adapter name from SystemConfiguration, e.g. "iPhone USB", "Wi-Fi".
    private static func hardwareDisplayName(bsdName: String) -> String? {
        guard !bsdName.isEmpty else { return nil }
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        for iface in all {
            if let bsd = SCNetworkInterfaceGetBSDName(iface) as String?, bsd == bsdName {
                return SCNetworkInterfaceGetLocalizedDisplayName(iface) as String?
            }
        }
        return nil
    }

    /// (local IP, router IP) from the SystemConfiguration dynamic store.
    private static func ipInfo(interface: String) -> (String, String) {
        guard let store = SCDynamicStoreCreate(nil, "NetPulse" as CFString, nil, nil) else {
            return ("", "")
        }
        var router = ""
        for family in ["IPv4", "IPv6"] {
            if let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/\(family)" as CFString) as? [String: Any],
               let r = global["Router"] as? String, !r.isEmpty {
                router = r
                break
            }
        }
        var ip = ""
        if !interface.isEmpty {
            for family in ["IPv4", "IPv6"] {
                if let v = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(interface)/\(family)" as CFString) as? [String: Any],
                   let addrs = v["Addresses"] as? [String], let first = addrs.first, !first.isEmpty {
                    ip = first
                    break
                }
            }
        }
        return (ip, router)
    }
}

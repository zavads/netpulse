import SwiftUI
import AppKit
import Combine
import ServiceManagement

extension Notification.Name {
    static let openStatsWindow = Notification.Name("netpulse.openStatsWindow")
    static let statsDidReset = Notification.Name("netpulse.statsDidReset")
}

// An AppKit menu-bar app has no implicit SwiftUI Settings window to restore.
@main
struct NetPulseApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var statsWindow: NSWindow?
    private var cancellable: AnyCancellable?
    private var statsObserver: NSObjectProtocol?
    private var lastPopoverClose: TimeInterval = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid).count > 1 {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)

        // One explicit deployment request. Later launches respect the user's toggle.
        if CommandLine.arguments.contains("--enable-login") {
            let service = SMAppService.mainApp
            if service.status == .notRegistered || service.status == .notFound {
                do { try service.register() }
                catch { NSLog("Login registration failed: %@", String(describing: error)) }
            }
            let result: String
            switch service.status {
            case .enabled: result = "enabled"
            case .requiresApproval: result = "requiresApproval"
            case .notRegistered: result = "notRegistered"
            case .notFound: result = "notFound"
            @unknown default: result = "unknown"
            }
            UserDefaults.standard.set(result, forKey: "lastLoginRegistration")
        }

        // On notched MacBooks an overcrowded menu bar hides new items;
        // ask for a spot near the right edge (points from the right screen edge).
        let posKey = "NSStatusItem Preferred Position NetPulse"
        if UserDefaults.standard.object(forKey: posKey) == nil {
            UserDefaults.standard.set(260.0, forKey: posKey)
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "NetPulse"
        if let button = item.button {
            // Fully monospaced font + fixed-width padding = the label never jumps.
            button.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
            button.target = self
            button.action = #selector(togglePopover)
        }
        statusItem = item
        WiFiWatch.shared.start()

        popover.behavior = .transient
        popover.delegate = self

        // One title update per tick: upSpeed is the last @Published the tick
        // mutates, so by the time this (async) sink runs, both values are fresh.
        cancellable = TrafficMonitor.shared.$upSpeed
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTitle() }
        updateTitle()

        statsObserver = NotificationCenter.default.addObserver(
            forName: .openStatsWindow, object: nil, queue: .main
        ) { [weak self] _ in
            self?.openStats()
        }

        if CommandLine.arguments.contains("--stats") {
            openStats()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && !popover.isShown { togglePopover() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        TrafficMonitor.shared.flushAndSaveSync()
    }

    /// Pads to 4 characters so the arrows always stay in the same place.
    private func pad(_ s: String) -> String {
        String(repeating: " ", count: max(0, 4 - s.count)) + s
    }

    private func updateTitle() {
        let m = TrafficMonitor.shared
        let watch = WiFiWatch.shared
        let radio = m.connection.kind == .wifi ? watch.link : nil
        statusItem?.button?.toolTip = radio?.summary ?? m.connection.kindTitle
        statusItem?.button?.title = "↓\(pad(Fmt.speedCompact(m.downSpeed))) ↑\(pad(Fmt.speedCompact(m.upSpeed)))"
        if let radio, let band = radio.band {
            statusItem?.button?.title += "  " + (watch.warning ? "⚠ " : "") + band.rawValue + "G·" + String(radio.channel)
        }
    }

    // MARK: - Popover
    // The hosting controller is created lazily on open and released on close,
    // so the SwiftUI view tree is not re-evaluated every second while hidden.

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // Clicking the status item while the popover is open closes it (transient)
        // BEFORE this action fires — don't immediately reopen it.
        let eventTime = NSApp.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime
        if eventTime - lastPopoverClose < 0.25 {
            return
        }
        if popover.contentViewController == nil {
            let root = PopoverView().environment(\.locale, Locale(identifier: "en_US")).environmentObject(TrafficMonitor.shared)
            popover.contentViewController = NSHostingController(rootView: root)
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate()
    }

    func popoverDidClose(_ notification: Notification) {
        lastPopoverClose = ProcessInfo.processInfo.systemUptime
        popover.contentViewController = nil
    }

    // MARK: - Statistics window
    // Same pattern: content torn down when the window closes.

    func openStats() {
        popover.performClose(nil)
        if let w = statsWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let host = NSHostingController(rootView: StatsView().environment(\.locale, Locale(identifier: "en_US")))
        let w = NSWindow(contentViewController: host)
        w.title = "NetPulse — Statistics"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.setContentSize(NSSize(width: 760, height: 600))
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        statsWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, w === statsWindow else { return }
        statsWindow?.contentViewController = nil
        statsWindow = nil
    }
}

// Use the property wrapper on toolchains without the SwiftUI State macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

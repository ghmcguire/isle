import AppKit
import SwiftUI
import IOKit.ps

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notch: NotchController!
    private var status: NSStatusItem!
    private var settingsWindow: NSWindow?

    func applicationWillTerminate(_ note: Notification) {
        if Services.shared.calls.muted { Services.shared.calls.setMute(false) }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        notch = NotchController()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = MenuBarIcon.image
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit Isle", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu

        // Standard Edit menu so ⌘V works in the settings fields.
        let main = NSMenu(), editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        for (t, s, k) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: t, action: Selector((s)), keyEquivalent: k)
        }
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main

        Services.shared.start()
        NotificationCenter.default.addObserver(forName: .openSettings, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.openSettings() }
        }
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Isle Settings"
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            settingsWindow = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.settingsWindow?.contentViewController = nil
                    self?.settingsWindow = nil
                    Services.shared.home.catalog = []
                }
            }
        }
        // Open where the pointer is; center() would pick whichever monitor has keyboard focus.
        if let w = settingsWindow, let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) {
            let area = screen.visibleFrame
            w.setFrameOrigin(NSPoint(x: area.midX - w.frame.width / 2, y: area.midY - w.frame.height / 2))
        }
        // macOS may refuse to activate a background app, so also raise the window itself.
        settingsWindow?.level = .floating
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
        settingsWindow?.orderFrontRegardless()
    }
}

extension Notification.Name { static let openSettings = Notification.Name("isle.openSettings") }

/// Owns every data source and routes external events to the island.
@MainActor
final class Services {
    static let shared = Services()
    let island = IslandModel()
    let home = HomeAssistant()
    let media = Media()
    let shelf = Shelf()
    let dev = DevTools()
    let discord = Discord()
    let calls = Calls()
    let agents = Agents()
    let hub = HubDev()
    let timers = Timers()
    let agenda = Agenda()
    let headphones = Headphones()
    private var powerSource: CFRunLoopSource?
    private var charging: Bool?

    func start() {
        home.connect()
        media.start()
        shelf.start()
        dev.start()
        discord.start()
        calls.start()
        timers.load()
        headphones.start()

        DistributedNotificationCenter.default().addObserver(forName: .init("dev.gabemcg.isle.event"), object: nil, queue: .main) { note in
            let info = note.userInfo as? [String: String] ?? [:]
            MainActor.assumeIsolated { Services.shared.handle(info) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Services.shared.home.connect() }
        }
        charging = Self.power()?.charging
        let callback: IOPowerSourceCallbackType = { _ in MainActor.assumeIsolated { Services.shared.powerChanged() } }
        if let src = IOPSNotificationCreateRunLoopSource(callback, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSource = src
        }
    }

    private func handle(_ info: [String: String]) {
        if info["agent"] != nil { agents.handle(info); return }
        if info["open"] == "settings" { NotificationCenter.default.post(name: .openSettings, object: nil); return }
        if info["open"] == "pins" { island.expand(.home); home.setEditing(true); return }
        if let tab = info["open"] {
            island.pinned = true
            island.expand(Tab(rawValue: tab) ?? .home)
            return
        }
        if let t = info["timer"] {
            if let s = Timers.seconds(t) { timers.add(seconds: s, name: info["name"] ?? "") }
            return
        }
        if info["close"] != nil { island.pinned = false; island.collapse(); return }
        dev.handle(info)
    }

    static func power() -> (percent: Int, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let d = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any],
              let pct = d[kIOPSCurrentCapacityKey] as? Int else { return nil }
        return (pct, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }

    private func powerChanged() {
        guard let p = Self.power(), p.charging != charging else { return }
        charging = p.charging
        island.flash(Activity(icon: p.charging ? "bolt.fill" : "battery.75percent", title: p.charging ? "Charging" : "On battery",
                              detail: "\(p.percent)%", tint: p.charging ? .green : .yellow))
    }
}

/// The island hanging from the menu bar, with level bars cut out. A template image, so it follows the menu bar's colour.
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 14), flipped: true) { _ in
            let island = NSBezierPath()
            island.move(to: NSPoint(x: 0, y: 1))
            island.curve(to: NSPoint(x: 2, y: 3), controlPoint1: NSPoint(x: 1.3, y: 1), controlPoint2: NSPoint(x: 2, y: 1.7))
            island.line(to: NSPoint(x: 2, y: 7.5))
            island.curve(to: NSPoint(x: 7, y: 12.5), controlPoint1: NSPoint(x: 2, y: 10.3), controlPoint2: NSPoint(x: 4.2, y: 12.5))
            island.line(to: NSPoint(x: 13, y: 12.5))
            island.curve(to: NSPoint(x: 18, y: 7.5), controlPoint1: NSPoint(x: 15.8, y: 12.5), controlPoint2: NSPoint(x: 18, y: 10.3))
            island.line(to: NSPoint(x: 18, y: 3))
            island.curve(to: NSPoint(x: 20, y: 1), controlPoint1: NSPoint(x: 18, y: 1.7), controlPoint2: NSPoint(x: 18.7, y: 1))
            island.close()
            NSColor.black.setFill()
            island.fill()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            for (x, h) in [(6.0, 3.5), (9.1, 6.0), (12.2, 4.5)] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 9.5 - h, width: 1.8, height: h), xRadius: 0.9, yRadius: 0.9).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Isle"
        return image
    }()
}

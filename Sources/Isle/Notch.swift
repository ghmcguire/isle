import AppKit
import SwiftUI
import Observation

enum Tab: String, CaseIterable {
    case call, home, music, calendar, files, dev, run, discord
    var icon: String {
        switch self {
        case .call: "video.fill"
        case .home: "house.fill"
        case .music: "music.note"
        case .calendar: "calendar"
        case .files: "tray.full.fill"
        case .dev: "hammer.fill"
        case .run: "display"
        case .discord: "bubble.left.and.bubble.right.fill"
        }
    }
}

struct Activity: Equatable {
    var icon: String
    var title: String
    var detail: String = ""
    var tint: Color = .white
    var tab: Tab = .home
}

@MainActor @Observable
final class IslandModel {
    var expanded = false
    var tab: Tab = .home
    var banner: Activity?
    var notch = CGSize(width: 200, height: 32)
    var pinned = false
    @ObservationIgnored private var bannerTask: Task<Void, Never>?

    func expand(_ t: Tab? = nil) {
        if let t { tab = t }
        bannerTask?.cancel()
        banner = nil
        expanded = true
    }

    func collapse() { expanded = false }

    /// Transient Dynamic Island style announcement.
    func flash(_ a: Activity, seconds: Double = 3.2) {
        guard !expanded else { return }
        bannerTask?.cancel()
        banner = a
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.banner = nil }
        }
    }
}

/// Something going on right now. The first is shown in the island; the rest get bubbles beside it.
enum Live: Hashable {
    case call, music, timer, event, task, agent
}

/// What the collapsed island is currently showing.
enum Compact: Equatable { case idle, live(Live), banner }

extension Services {
    var live: [Live] {
        var l: [Live] = []
        if calls.call != nil { l.append(.call) }
        if media.playing { l.append(.music) }
        if !timers.active.isEmpty { l.append(.timer) }
        if agenda.soon != nil { l.append(.event) }
        if taskCount > 0 { l.append(.task) }
        if !agents.active.isEmpty { l.append(.agent) }
        return l
    }

    var taskCount: Int { dev.running.count + hub.runningBuilds.count }

    var compact: Compact {
        if island.banner != nil { return .banner }
        return live.first.map { Compact.live($0) } ?? .idle
    }

    var bubbles: [Live] { island.expanded || island.banner != nil ? [] : Array(live.dropFirst().prefix(3)) }

    func bubbleWidth(_ l: Live) -> CGFloat {
        let d = island.notch.height - 2
        return l == .timer || l == .event ? d + 32 : d
    }

    /// Room the bubbles need to the right of the island, gaps included.
    var bubbleStrip: CGFloat { bubbles.reduce(0) { $0 + bubbleWidth($1) + 6 } }

    var islandSize: CGSize {
        let n = island.notch
        if island.expanded { return CGSize(width: 720, height: n.height + 190) }
        switch compact {
        case .idle: return n
        case .live: return CGSize(width: n.width + 92, height: n.height)
        case .banner: return CGSize(width: max(n.width + 140, 380), height: n.height + 48)
        }
    }

    /// The window stays centred on the notch, so it mirrors the bubble room on the left; that side
    /// is fully transparent and clicks fall through it.
    var windowSize: CGSize { CGSize(width: islandSize.width + 2 * bubbleStrip, height: islandSize.height) }

    func tab(for l: Live) -> Tab {
        switch l {
        case .call: .call
        case .music: .music
        case .timer, .event: .calendar
        case .task: hub.runningBuilds.isEmpty ? .dev : .run
        case .agent: .dev
        }
    }
}

final class NotchPanel: NSPanel {
    // Key only when a text field asks for it, so hovering never steals typing focus.
    override var canBecomeKey: Bool { true }
    // Keep AppKit from pushing the panel below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Hover detection through tracking areas: costs nothing until the pointer actually crosses one.
final class HoverView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?
    /// Measured from the top centre of the window.
    var zones: [NSRect] = [] { didSet { if zones != oldValue { updateTrackingAreas() } } }
    private var areas: [NSTrackingArea] = []
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        areas.forEach(removeTrackingArea)
        areas = zones.map { z in
            let rect = NSRect(x: bounds.midX + z.minX, y: isFlipped ? z.minY : bounds.height - z.maxY, width: z.width, height: z.height)
            let a = NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
            addTrackingArea(a)
            return a
        }
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchController {
    private let panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var screen: NSScreen?
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var shrinkTask: Task<Void, Never>?
    private var model: IslandModel { Services.shared.island }
    private var host: HoverView<IslandView>!

    init() {
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true

        host = HoverView(rootView: IslandView())
        host.sizingOptions = []
        host.onHover = { [weak self] inside in self?.hover(inside) }
        panel.contentView = host

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        place()
        panel.orderFrontRegardless()
        observe()
    }

    private func place() {
        let s = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
        screen = s
        if let s, s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            model.notch = CGSize(width: s.frame.width - l.width - r.width, height: s.safeAreaInsets.top)
        } else {
            model.notch = CGSize(width: 200, height: 26)
        }
        setFrame(Services.shared.windowSize)
        host.zones = zones
    }

    private func setFrame(_ size: CGSize) {
        guard let f = screen?.frame else { return }
        panel.setFrame(NSRect(x: (f.midX - size.width / 2).rounded(), y: f.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    /// The window hugs the island so it never steals clicks. It grows before an animation and shrinks after one.
    private func observe() {
        let (size, zones) = withObservationTracking { (Services.shared.windowSize, self.zones) } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        host.zones = zones
        shrinkTask?.cancel()
        let cur = panel.frame.size
        setFrame(CGSize(width: max(cur.width, size.width), height: max(cur.height, size.height)))
        shrinkTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            if !Task.isCancelled { self?.setFrame(size) }
        }
    }

    /// The island, then the bubbles beside it, measured from the top centre of the screen.
    private var zones: [NSRect] {
        let s = Services.shared, island = s.islandSize
        var z = [NSRect(x: -island.width / 2, y: 0, width: island.width, height: island.height)]
        if s.bubbleStrip > 0 { z.append(NSRect(x: island.width / 2, y: 0, width: s.bubbleStrip, height: model.notch.height)) }
        return z
    }

    private var pointer: CGPoint? {
        guard let f = screen?.frame else { return nil }
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x - f.midX, y: f.maxY - m.y)
    }

    private var pointerInside: Bool { pointer.map { p in zones.contains { $0.insetBy(dx: -2, dy: -2).contains(p) } } ?? false }

    /// Which bubble is under the pointer, if any.
    private var hoveredBubble: Live? {
        let s = Services.shared
        guard let p = pointer else { return nil }
        var x = s.islandSize.width / 2
        for l in s.bubbles {
            let next = x + s.bubbleWidth(l) + 6
            if p.x > x && p.x <= next { return l }
            x = next
        }
        return nil
    }

    private func hover(_ inside: Bool) {
        if inside {
            model.pinned = false
            closeTask?.cancel()
            guard !model.expanded else { return }
            openTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(70))
                guard let self, !Task.isCancelled, self.pointerInside else { return }
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                // The page follows what's under the pointer: a bubble, else the announcement, else the
                // island's own activity. With nothing going on, the last page stays.
                let s = Services.shared
                let page = self.hoveredBubble.map { s.tab(for: $0) } ?? self.model.banner?.tab ?? s.live.first.map { s.tab(for: $0) }
                self.model.expand(page)
            }
        } else {
            // Crossing from the island to a bubble leaves one zone for another.
            guard model.expanded || !pointerInside else { return }
            openTask?.cancel()
            closeTask?.cancel()
            closeTask = Task { [weak self] in
                repeat {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard let self, !Task.isCancelled, !self.model.pinned else { return }
                    // Stay open during a drag out of the shelf or while a menu is up.
                    if !self.pointerInside && NSEvent.pressedMouseButtons == 0 && RunLoop.main.currentMode != .eventTracking {
                        self.model.collapse()
                        return
                    }
                } while self?.model.expanded == true
            }
        }
    }
}

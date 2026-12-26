import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + top, y: r.minY + top), control: CGPoint(x: r.minX + top, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + top, y: r.maxY - bottom))
        p.addQuadCurve(to: CGPoint(x: r.minX + top + bottom, y: r.maxY), control: CGPoint(x: r.minX + top, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - top - bottom, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - top, y: r.maxY - bottom), control: CGPoint(x: r.maxX - top, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - top, y: r.minY + top))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - top, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Equalizer bars / spinner animated by the render server, so the app itself stays asleep.
struct LoopingIndicator: NSViewRepresentable {
    enum Kind { case bars, spinner }
    var kind: Kind
    var color: NSColor

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 18, height: 16))
        v.wantsLayer = true
        guard let root = v.layer else { return v }
        if kind == .bars {
            for i in 0..<4 {
                let bar = CALayer()
                bar.backgroundColor = color.cgColor
                bar.cornerRadius = 1.25
                bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                bar.bounds = CGRect(x: 0, y: 0, width: 2.5, height: 14)
                bar.position = CGPoint(x: 2.5 + Double(i) * 4.3, y: 8)
                let a = CABasicAnimation(keyPath: "transform.scale.y")
                a.fromValue = 0.25
                a.toValue = 1.0
                a.duration = [0.42, 0.31, 0.5, 0.37][i]
                a.autoreverses = true
                a.repeatCount = .infinity
                a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
                bar.add(a, forKey: "bounce")
                root.addSublayer(bar)
            }
        } else {
            let ring = CAShapeLayer()
            ring.frame = CGRect(x: 2, y: 1, width: 14, height: 14)
            ring.path = CGPath(ellipseIn: CGRect(x: 1, y: 1, width: 12, height: 12), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = color.cgColor
            ring.lineWidth = 2
            ring.lineCap = .round
            ring.strokeEnd = 0.7
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.toValue = -2 * Double.pi
            a.duration = 0.9
            a.repeatCount = .infinity
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            ring.add(a, forKey: "spin")
            root.addSublayer(ring)
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        for layer in nsView.layer?.sublayers ?? [] {
            if let ring = layer as? CAShapeLayer { ring.strokeColor = color.cgColor } else { layer.backgroundColor = color.cgColor }
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? { CGSize(width: 18, height: 16) }
}

struct IslandView: View {
    private var s: Services { .shared }
    @State private var dropping = false

    var body: some View {
        let size = s.islandSize
        let expanded = s.island.expanded
        let compact = s.compact
        let shape = NotchShape(top: expanded ? 14 : 6, bottom: expanded ? 26 : (compact == .banner ? 20 : 10))
        ZStack(alignment: .top) {
            shape.fill(.black)
            if expanded && s.island.tab == .music, let art = s.media.current.backdrop {
                Backdrop(art: art, size: size, notch: s.island.notch.height)
                    .clipShape(shape)
                    .transition(.opacity)
            } else if expanded {
                TabBackdrop(colors: pageColors, size: size, notch: s.island.notch.height)
                    .id(s.island.tab)   // crossfades from page to page
                    .clipShape(shape)
                    .transition(.opacity)
            }
            content(expanded: expanded, compact: compact)
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(shape)
            cover(expanded: expanded, compact: compact)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
            // Open: a floating pill over the page. Closed: the island itself grows to hold it.
            if let g = s.island.gauge {
                GaugeView(gauge: g)
                    .frame(width: 250, height: 34)
                    .background(Capsule().fill(.black.opacity(expanded ? 0.82 : 0)))
                    .overlay(Capsule().strokeBorder(.white.opacity(expanded ? 0.14 : 0)))
                    .padding(.top, expanded ? size.height - 48 : s.island.notch.height + 2)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(shape)
        .overlay(alignment: .topTrailing) {
            bubbleRow.alignmentGuide(.trailing) { $0[.leading] - 6 }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.36, dampingFraction: 0.74), value: size)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: s.island.tab)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: s.island.gauge)
        .animation(.spring(response: 0.42, dampingFraction: 0.68), value: s.bubbles)
        .animation(.easeInOut(duration: 0.5), value: s.media.title)
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            s.shelf.accept(providers)
            return true
        }
        .onChange(of: dropping) { _, on in if on { s.island.expand(.files) } }
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
    }

    /// The Home page takes its colours from whatever lights are on.
    private var pageColors: (Color, Color) {
        let tab = s.island.tab
        guard tab == .home else { return tab.colors }
        let lit = s.home.favorites.compactMap { s.home.entities[$0] }.filter { $0.domain == "light" && $0.on }.map(\.glow)
        guard let first = lit.first else { return tab.colors }
        return (first, lit.dropFirst().first { $0 != first } ?? first)
    }

    /// The same cover in the island and on the music page, so it grows from one into the other.
    @ViewBuilder
    private func cover(expanded: Bool, compact: Compact) -> some View {
        let notch = s.island.notch.height
        let big = expanded && s.island.tab == .music && !s.media.title.isEmpty
        if big || (!expanded && compact == .live(.music)) {
            let side: CGFloat = big ? 118 : 20
            Artwork(size: side, radius: big ? 14 : 5)
                .shadow(color: .black.opacity(big ? 0.55 : 0), radius: 12, y: 5)
                .scaleEffect(big && !s.media.playing ? 0.9 : 1)
                .animation(.spring(response: 0.4, dampingFraction: 0.65), value: s.media.playing)
                .onTapGesture { s.media.open() }
                .help("Open this song")
                .allowsHitTesting(big)
                // Matches the room left by the wings and by MusicTab.
                .offset(x: big ? 28 : 13, y: big ? notch + 33 : (notch - side) / 2)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private func content(expanded: Bool, compact: Compact) -> some View {
        let notch = s.island.notch
        if expanded {
            VStack(spacing: 8) {
                header.frame(height: notch.height)
                Group {
                    switch s.island.tab {
                    case .call: CallTab()
                    case .home: HomeTab()
                    case .music: MusicTab()
                    case .files: FilesTab(dropping: dropping)
                    case .dev: DevTab()
                    case .calendar: CalendarTab()
                    case .run: HubDevTab()
                    case .discord: DiscordTab()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(s.island.tab)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 14)
            .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .top)))
        } else {
            switch compact {
            case .idle, .gauge: EmptyView()
            case .live(let l):
                wings {
                    if l == .music { Color.clear.frame(width: 20, height: 20) }
                    else if l == .timer || l == .event { liveIcon(l, size: 20).frame(width: 24, height: 24).overlay { ring(l) } }
                    else { liveIcon(l, size: 20) }
                } trailing: { liveValue(l) }
            case .banner:
                if let b = s.island.banner {
                    HStack(spacing: 10) {
                        // Read live: the cover often arrives a moment after the title.
                        if let art = b.cover.flatMap(s.media.art(of:)) {
                            Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                                .frame(width: 32, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .transition(.opacity)
                        } else if let app = b.agent {
                            AgentIcon(app: app, size: 30)
                                .overlay(alignment: .bottomTrailing) {
                                    if b.icon != "sparkles" { badge(b.icon, AgentStyle.color(app)) }
                                }
                                .frame(width: 32)
                        } else {
                            Image(systemName: b.icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(b.tint)
                                .symbolEffect(.bounce, options: .nonRepeating, value: b)
                                .frame(width: 32)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(b.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            if !b.detail.isEmpty { Text(b.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 22)
                    .frame(height: 44)
                    .padding(.top, notch.height)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    @ViewBuilder
    private func liveIcon(_ l: Live, size: CGFloat) -> some View {
        switch l {
        case .music: Artwork(size: size, radius: 5)
        case .call:
            Image(systemName: s.calls.muted ? "mic.slash.fill" : s.calls.call?.phone == true ? "phone.fill" : "video.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(s.calls.muted ? .red : .green)
        case .timer: Image(systemName: "timer").font(.system(size: 12, weight: .semibold)).foregroundStyle(.yellow)
        case .event: Image(systemName: "calendar").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
        case .task: LoopingIndicator(kind: .spinner, color: .systemBlue)
        case .agent:
            if let a = s.agents.lead {
                AgentIcon(app: a.app, size: size)
                    .overlay(alignment: .bottomTrailing) {
                        if a.state == "waiting" { badge("hand.raised.fill", AgentStyle.color(a.app)) }
                    }
            }
        }
    }

    @ViewBuilder
    private func liveValue(_ l: Live) -> some View {
        switch l {
        case .music: LoopingIndicator(kind: .bars, color: s.media.current.tint)
        case .call: Circle().fill(s.calls.muted ? .red : .green).frame(width: 8, height: 8)
        case .timer:
            if let t = s.timers.active.first { compactTime { CountdownText(end: t.end) }.foregroundStyle(.yellow) }
        case .event:
            if let e = s.agenda.soon {
                compactTime {
                    if e.start > .now { CountdownText(end: e.start) } else { Text("now") }
                }
            }
        case .task: Text("\(s.taskCount)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.blue)
        case .agent:
            if let a = s.agents.lead {
                let color = AgentStyle.color(a.app)
                if s.agents.active.count > 1 { Text("\(s.agents.active.count)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(color) }
                else if a.state == "waiting" { Image(systemName: "hand.raised.fill").font(.system(size: 12)).foregroundStyle(color) }
                else { LoopingIndicator(kind: .spinner, color: NSColor(color)).id(a.app) }
            }
        }
    }

    /// A state mark tucked into an icon's corner.
    private func badge(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 7, weight: .black)).foregroundStyle(.black)
            .frame(width: 13, height: 13)
            .background(Circle().fill(color))
            .overlay(Circle().strokeBorder(.black, lineWidth: 1.5))
            .offset(x: 4, y: 3)
    }

    /// Time left, for the activities that have an end.
    @ViewBuilder
    private func ring(_ l: Live) -> some View {
        if l == .agent, let a = s.agents.lead {
            Capsule().strokeBorder(AgentStyle.color(a.app).opacity(0.8), lineWidth: 1.5)
        } else if l == .timer, let t = s.timers.active.first, let total = t.total {
            Ring(shape: Capsule().inset(by: 1.5), end: t.end, total: total, color: .yellow)
        } else if l == .event, let e = s.agenda.soon {
            Ring(shape: Capsule().inset(by: 1.5), end: e.start, total: 600, color: .white)
        }
    }

    private func compactTime<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content().font(.system(size: 11, weight: .bold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.6).multilineTextAlignment(.center).frame(width: 36)
    }

    /// Detached black droplets, like the Dynamic Island's second activity.
    private var bubbleRow: some View {
        HStack(spacing: 6) {
            ForEach(s.bubbles, id: \.self) { l in
                HStack(spacing: 2) {
                    liveIcon(l, size: s.island.notch.height - (l == .agent ? 14 : 8))
                    if l == .timer || l == .event { liveValue(l) }
                }
                .frame(width: s.bubbleWidth(l), height: s.island.notch.height - 2)
                .background(Capsule().fill(.black))
                .overlay { ring(l) }
                .transition(.move(edge: .leading).combined(with: .scale(scale: 0.4)).combined(with: .opacity))
            }
        }
        .fixedSize()
    }

    private func wings<L: View, T: View>(@ViewBuilder leading: () -> L, @ViewBuilder trailing: () -> T) -> some View {
        HStack(spacing: 0) {
            leading().frame(width: 46)
            Spacer(minLength: s.island.notch.width)
            trailing().frame(width: 46)
        }
        .frame(height: s.island.notch.height)
        .transition(.opacity.combined(with: .scale))
    }

    private var header: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases.filter { $0 == s.island.tab || s.hasContent($0) }, id: \.self) { t in
                Button { s.island.tab = t } label: {
                    Image(systemName: t.icon).font(.system(size: 11, weight: .semibold))
                        .frame(width: 30, height: 22)
                        .background(Capsule().fill(t.accent.opacity(s.island.tab == t ? 0.55 : 0)))
                        .foregroundStyle(s.island.tab == t ? .white : .white.opacity(0.5))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(t == .run ? "Hub Dev" : t.rawValue.capitalized)
            }
            Spacer()
            if let p = Services.power() {
                Label("\(p.percent)%", systemImage: p.charging ? "bolt.fill" : "battery.75percent")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            Button { NotificationCenter.default.post(name: .openSettings, object: nil) } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 11)).foregroundStyle(.gray).frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
        }
    }
}

/// A volume bar, or a skip arrow that slides with your fingers and lights up once the swipe counts.
struct GaugeView: View {
    var gauge: Gauge

    var body: some View {
        if gauge.kind == .level {
            HStack(spacing: 10) {
                Image(systemName: gauge.icon).font(.system(size: 13, weight: .semibold)).frame(width: 20)
                Capsule().fill(.white.opacity(0.18))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in Capsule().fill(.white).frame(width: g.size.width * gauge.value) }
                    }
                    .frame(height: 6)
                Text(gauge.title).font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit()).frame(width: 36, alignment: .trailing)
            }
            .padding(.horizontal, 16)
        } else {
            let way: CGFloat = gauge.kind == .forward ? -1 : 1   // follows the fingers
            ZStack {
                Text(gauge.title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(gauge.armed ? .primary : .secondary)
                    .offset(x: -way * 44)
                ZStack {
                    Circle().fill(.white.opacity(gauge.armed ? 1 : 0.12))
                    Circle().trim(from: 0, to: gauge.value).stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                    Image(systemName: gauge.icon).font(.system(size: 11, weight: .bold))
                        .foregroundStyle(gauge.armed ? .black : .white)
                        .symbolEffect(.bounce, value: gauge.armed)
                }
                .frame(width: 28, height: 28)
                .scaleEffect(gauge.armed ? 1.12 : 1)
                .offset(x: way * 44 * gauge.value)
            }
        }
    }
}

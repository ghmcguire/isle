import SwiftUI
import AppKit

extension Entity {
    var dimmable: Bool { domain == "light" && modes.contains { $0 != "onoff" && $0 != "unknown" } }
    var hasTemperature: Bool { modes.contains("color_temp") }
    var hasColor: Bool { modes.contains { ["hs", "xy", "rgb", "rgbw", "rgbww"].contains($0) } }
    /// What the light is giving off, as far as Home Assistant knows.
    var glow: Color {
        guard let c = rgb, c.count == 3 else { return .yellow }
        return Color(red: c[0] / 255, green: c[1] / 255, blue: c[2] / 255)
    }
}

/// A pinned light that dims: click to toggle, drag sideways to set the brightness.
struct LightTile: View {
    var light: Entity
    var adjust: () -> Void
    private var ha: HomeAssistant { Services.shared.home }

    var body: some View {
        let level = ha.level(light)
        let lit = light.on || ha.held[light.id] != nil
        GeometryReader { g in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: light.icon).font(.system(size: 14))
                    Spacer()
                    if lit { Text("\(Int((level * 100).rounded()))%").font(.system(size: 10, weight: .semibold).monospacedDigit()) }
                    Button(action: adjust) {
                        Image(systemName: light.hasColor ? "paintpalette.fill" : "slider.horizontal.3")
                            .font(.system(size: 10)).frame(width: 18, height: 14).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(light.hasColor ? "Color and brightness" : "Brightness")
                }
                Text(light.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .shadow(color: .black.opacity(lit ? 0.7 : 0), radius: 2)
            .padding(9)
            .frame(width: g.size.width, height: g.size.height)
            .background {
                ZStack(alignment: .leading) {
                    if lit {
                        light.glow.opacity(0.22)
                        light.glow.opacity(0.6).frame(width: g.size.width * level)
                    } else {
                        Color.white.opacity(0.09)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .contentShape(Rectangle())
            .onTapGesture { Services.shared.home.tap(light) }
            .gesture(DragGesture(minimumDistance: 5)
                .onChanged { ha.set(light.id, to: $0.location.x / g.size.width) })
        }
        .frame(height: 50)
        .help("Click to toggle. Scroll or drag to dim.")
        .modifier(Scrollable(id: light.id))
    }
}

/// Marks a light's controls with an invisible AppKit view, so a scroll can ask what is under the
/// pointer at that moment. (`onHover` doesn't fire in a panel that never becomes active.)
struct Scrollable: ViewModifier {
    var id: String
    func body(content: Content) -> some View { content.background(LightArea(id: id)) }
}

private struct LightArea: NSViewRepresentable {
    var id: String
    func makeNSView(context: Context) -> LightProbe { LightProbe() }
    func updateNSView(_ view: LightProbe, context: Context) { view.light = id }
}

final class LightProbe: NSView {
    var light = ""
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The light whose controls cover a point given in window coordinates.
    static func light(at point: NSPoint, in view: NSView?) -> String? {
        guard let view, !view.isHidden else { return nil }
        if let p = view as? LightProbe { return p.bounds.contains(p.convert(point, from: nil)) ? p.light : nil }
        return view.subviews.lazy.compactMap { light(at: point, in: $0) }.first
    }
}

/// A draggable bar over a gradient that shows what each position will look like.
struct BarSlider: View {
    var icon: String
    var value: Double
    var colors: [Color]
    var label: (Double) -> String
    var change: (Double, Bool) -> Void
    var unset = false   // no reading: the light is in another mode
    @State private var held: Double?
    @State private var release: Task<Void, Never>?

    var body: some View {
        let v = held ?? value
        let blank = unset && held == nil
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    Circle().fill(.white).shadow(radius: 2).frame(width: 20, height: 20)
                        .offset(x: 2 + (g.size.width - 24) * v)
                        .opacity(blank ? 0 : 1)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { set(($0.location.x - 12) / (g.size.width - 24), final: false) }
                    .onEnded { set(($0.location.x - 12) / (g.size.width - 24), final: true) })
            }
            .frame(height: 24)
            Text(blank ? "—" : label(v)).font(.system(size: 11, weight: .semibold).monospacedDigit()).frame(width: 46, alignment: .trailing)
        }
    }

    private func set(_ x: Double, final: Bool) {
        let v = min(1, max(0, x))
        held = v
        change(v, final)
        release?.cancel()
        guard final else { return }
        release = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { held = nil }
        }
    }
}

/// Hue around the rim, saturation from the white middle outwards.
struct ColorWheel: View {
    var hue: Double
    var saturation: Double
    var change: (Double, Double, Bool) -> Void
    @State private var held: (hue: Double, saturation: Double)?
    @State private var release: Task<Void, Never>?

    var body: some View {
        let h = held?.hue ?? hue, s = held?.saturation ?? saturation
        GeometryReader { g in
            let radius = min(g.size.width, g.size.height) / 2
            let angle = h * 2 * .pi   // clockwise from three o'clock, as the gradient runs
            ZStack {
                Circle().fill(AngularGradient(colors: (0...12).map { Color(hue: Double($0) / 12, saturation: 1, brightness: 1) }, center: .center))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
                Circle().fill(Color(hue: h, saturation: s, brightness: 1))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .frame(width: 18, height: 18)
                    .offset(x: cos(angle) * s * (radius - 9), y: sin(angle) * s * (radius - 9))
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { pick($0.location, radius: radius, final: false) }
                .onEnded { pick($0.location, radius: radius, final: true) })
        }
    }

    private func pick(_ point: CGPoint, radius: Double, final: Bool) {
        let dx = point.x - radius, dy = point.y - radius
        let turn = atan2(dy, dx) / (2 * .pi)
        let h = turn < 0 ? turn + 1 : turn
        let s = min(1, hypot(dx, dy) / (radius - 9))
        held = (h, s)
        change(h, s, final)
        release?.cancel()
        guard final else { return }
        release = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { held = nil }
        }
    }
}

/// Brightness, warmth and color for one light.
struct LightPanel: View {
    var light: Entity
    var back: () -> Void
    private var ha: HomeAssistant { Services.shared.home }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button(action: back) { Image(systemName: "chevron.left").frame(width: 22, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                Circle().fill(light.on ? light.glow : .gray.opacity(0.4)).frame(width: 10, height: 10)
                Text(light.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                Button(light.on ? "Turn off" : "Turn on") { ha.tap(light) }.controlSize(.small)
            }
            HStack(spacing: 18) {
                if light.hasColor {
                    ColorWheel(hue: (light.hs?.first ?? 0) / 360, saturation: (light.hs?.last ?? 0) / 100) { h, s, final in
                        ha.adjust(light.id, ["hs_color": [h * 360, s * 100]], final: final)
                    }
                    .frame(width: 132, height: 132)
                }
                VStack(spacing: 10) {
                    BarSlider(icon: "sun.max.fill", value: ha.level(light),
                              colors: [.white.opacity(0.08), light.glow],
                              label: { "\(Int(($0 * 100).rounded()))%" }) { v, _ in
                        ha.set(light.id, to: v)
                    }
                    if light.hasTemperature {
                        let low = Double(light.minKelvin), span = Double(max(1, light.maxKelvin - light.minKelvin))
                        BarSlider(icon: "thermometer.medium", value: min(1, max(0, (Double(light.kelvin ?? (light.minKelvin + light.maxKelvin) / 2) - low) / span)),
                                  colors: [Color(red: 1, green: 0.58, blue: 0.16), Color(red: 1, green: 0.85, blue: 0.68), Color(red: 0.8, green: 0.89, blue: 1)],
                                  label: { "\(Int((low + $0 * span) / 50) * 50)K" },
                                  change: { v, final in ha.adjust(light.id, ["color_temp_kelvin": Int(low + v * span)], final: final) },
                                  unset: light.kelvin == nil)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .modifier(Scrollable(id: light.id))
    }
}

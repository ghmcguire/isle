import SwiftUI

extension Color {
    init(_ hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

extension Tab {
    /// Each page has its own pair, so you can tell where you are from the corner of your eye.
    var colors: (Color, Color) {
        switch self {
        case .call: (Color(0x1FB866), Color(0x0E8F9E))
        case .home: (Color(0xF29F3D), Color(0xC2486B))
        case .music: (Color(0x5B6CFF), Color(0x9B4DD6))
        case .calendar: (Color(0xE8506A), Color(0x7A4BE0))
        case .files: (Color(0x14A8B5), Color(0x2F6BE8))
        case .dev: (Color(0x8B5CF6), Color(0x2F6BE8))
        case .run: (Color(0x2F7BF5), Color(0x12B5C9))
        case .discord: (Color(0x5865F2), Color(0xA45CE0))
        }
    }
    var accent: Color { colors.0 }
}

/// Black where it meets the notch, so it still reads as hardware, then washing into colour.
/// Static gradients: drawn once, nothing animating.
struct TabBackdrop: View {
    var colors: (Color, Color)
    var size: CGSize
    var notch: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(colors: [colors.0.opacity(0.20), colors.1.opacity(0.20)], startPoint: .leading, endPoint: .trailing)
            RadialGradient(colors: [colors.0.opacity(0.48), .clear], center: .bottomLeading, startRadius: 0, endRadius: size.width * 0.55)
            RadialGradient(colors: [colors.1.opacity(0.48), .clear], center: .bottomTrailing, startRadius: 0, endRadius: size.width * 0.55)
        }
        .frame(width: size.width, height: size.height)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                     .init(color: .clear, location: notch * 0.6 / max(size.height, 1)),
                                     .init(color: .black, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }
}

/// Frosted surface with a lit top edge.
struct Card: ViewModifier {
    var radius: CGFloat = 14
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(LinearGradient(colors: [.white.opacity(0.11), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom)).allowsHitTesting(false))
    }
}

/// A button-sized card that fills with colour while it is on.
struct Tile: ViewModifier {
    var on = false
    var tint = Color.yellow
    func body(content: Content) -> some View {
        if on {
            content.background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.gradient)).foregroundStyle(.black)
        } else {
            content.modifier(Card(radius: 12)).foregroundStyle(.white)
        }
    }
}

struct Heading: View {
    var title: String, icon: String, tint: Color
    var count = 0
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(tint)
            Text(title).font(.system(size: 11, weight: .bold, design: .rounded))
            if count > 0 {
                Text("\(count)").font(.system(size: 9, weight: .bold, design: .rounded))
                    .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(tint.opacity(0.35)))
            }
        }
        .frame(height: 16)
    }
}

/// An icon on a soft disc of colour, for the places where there is nothing to list.
struct Badge: View {
    var icon: String, tint: Color
    var size: CGFloat = 44
    var body: some View {
        Image(systemName: icon).font(.system(size: size * 0.42, weight: .semibold))
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: [tint.opacity(0.55), tint.opacity(0.18)], startPoint: .top, endPoint: .bottom)))
            .overlay(Circle().strokeBorder(.white.opacity(0.14)))
    }
}

struct PillButtonStyle: ButtonStyle {
    var tint = Color.white
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 11).padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.45 : 0.24)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
            .contentShape(Capsule())
    }
}

struct Hint: View {
    var icon: String, text: String
    var button: String?
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 8) {
            Badge(icon: icon, tint: Services.shared.island.tab.accent)
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
            if let button { Button(button, action: action).buttonStyle(PillButtonStyle()) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

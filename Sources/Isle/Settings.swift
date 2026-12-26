import SwiftUI
import ServiceManagement

/// Settings dressed like the island: black at the edge, each pane washed in its own pair of colours.
struct SettingsView: View {
    enum Pane: String, CaseIterable {
        case home = "Home Assistant", pins = "Pinned controls", general = "General"
        var icon: String {
            switch self {
            case .home: "house.fill"
            case .pins: "pin.fill"
            case .general: "gearshape.fill"
            }
        }
        var colors: (Color, Color) {
            switch self {
            case .home: (Color(0xF29F3D), Color(0xC2486B))
            case .pins: (Color(0x8B5CF6), Color(0x2F6BE8))
            case .general: (Color(0x14A8B5), Color(0x2F6BE8))
            }
        }
        var subtitle: String {
            switch self {
            case .home: "Where your lights and speakers live"
            case .pins: "What shows up on the Home page"
            case .general: "How Isle behaves on this Mac"
            }
        }
    }

    private var ha: HomeAssistant { Services.shared.home }
    @State private var pane = Pane.home
    @State private var url = Services.shared.home.baseURL
    @State private var token = ""
    @State private var search = ""
    @State private var login = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Badge(icon: pane.icon, tint: pane.colors.0)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pane.rawValue).font(.system(size: 20, weight: .bold, design: .rounded))
                        Text(pane.subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                switch pane {
                case .home: connection
                case .pins: pins
                case .general: general
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 660, height: 440)
        .background {
            ZStack {
                Color.black
                // The window is taller than the content by its title bar, so measure it.
                GeometryReader { g in
                    TabBackdrop(colors: pane.colors, size: g.size, notch: 60)
                        .opacity(0.8)
                        .id(pane)
                }
            }
            .ignoresSafeArea()
        }
        .animation(.easeInOut(duration: 0.25), value: pane)
        .preferredColorScheme(.dark)
        .onAppear { ha.loadCatalog() }
        .onChange(of: ha.connected) { _, c in if c { ha.loadCatalog() } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Isle").font(.system(size: 17, weight: .heavy, design: .rounded))
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1")")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                }
            }
            .padding(.bottom, 14)
            ForEach(Pane.allCases, id: \.self) { p in
                Button { pane = p } label: {
                    HStack(spacing: 8) {
                        Image(systemName: p.icon).font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(p.colors.0.gradient))
                        Text(p.rawValue).font(.system(size: 12, weight: .semibold))
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(pane == p ? 0.12 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(width: 190)
        .background(Color.white.opacity(0.04).ignoresSafeArea())
    }

    // MARK: Panes

    private var connection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                field("Address", "network") { TextField("", text: $url, prompt: Text("http://homeassistant.local:8123")) }
                field("Long-lived access token", "key.fill") {
                    SecureField("", text: $token, prompt: Text(Keychain.get("ha.token").isEmpty ? "Paste token" : "Saved in Keychain — paste to replace"))
                }
            }
            .padding(14)
            .modifier(Card())
            HStack(spacing: 8) {
                Circle().fill(ha.connected ? .green : .gray).frame(width: 8, height: 8)
                Text(ha.status).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                Spacer()
                Button("Create token…") { if let u = URL(string: url + "/profile/security") { NSWorkspace.shared.open(u) } }
                    .buttonStyle(PillButtonStyle())
                Button("Save & Connect") {
                    UserDefaults.standard.set(url.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), forKey: "ha.url")
                    if !token.isEmpty { Keychain.set("ha.token", token.trimmingCharacters(in: .whitespacesAndNewlines)); token = "" }
                    ha.connect()
                }
                .buttonStyle(PillButtonStyle(tint: pane.colors.0))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var pins: some View {
        let found = ha.catalog.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    TextField("", text: $search, prompt: Text("Search lights, scenes, scripts"))
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .modifier(Card(radius: 10))
                Text("\(ha.favorites.count) pinned").font(.system(size: 11, weight: .bold, design: .rounded))
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Capsule().fill(pane.colors.0.opacity(0.4)))
            }
            if ha.catalog.isEmpty {
                empty(ha.connected ? "Loading…" : "Connect to Home Assistant to choose controls")
            } else if found.isEmpty {
                empty("Nothing matches “\(search)”")
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) { ForEach(found) { row($0) } }
                }
                .scrollIndicators(.never)
            }
        }
    }

    private func row(_ e: Entity) -> some View {
        let pinned = ha.favorites.contains(e.id)
        return Button { ha.setFavorite(e.id, !pinned) } label: {
            HStack(spacing: 10) {
                Image(systemName: e.icon).font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(pinned ? AnyShapeStyle(pane.colors.0.gradient) : AnyShapeStyle(.white.opacity(0.1))))
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(e.id).font(.system(size: 10)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: pinned ? "pin.circle.fill" : "plus.circle")
                    .font(.system(size: 17)).foregroundStyle(pinned ? .white : .white.opacity(0.35))
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.white.opacity(pinned ? 0.11 : 0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(pinned ? .isSelected : [])
    }

    private var general: some View {
        VStack(spacing: 0) {
            toggle("Launch at login", "Start Isle when you sign in", "power", $login)
                .onChange(of: login) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { login = SMAppService.mainApp.status == .enabled }
                }
            Divider().padding(.leading, 52).padding(.trailing, 12)
            toggle("Discord notifications", "Show new messages in the notch", "bubble.left.and.bubble.right.fill",
                   Binding(get: { Services.shared.discord.enabled }, set: { Services.shared.discord.enabled = $0 }))
        }
        .modifier(Card())
    }

    // MARK: Pieces

    private func field<F: View>(_ label: String, _ icon: String, @ViewBuilder _ input: () -> F) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(label, systemImage: icon).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.7))
            input().textFieldStyle(.plain).labelsHidden()
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.35)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.1)))
        }
    }

    private func toggle(_ title: String, _ detail: String, _ icon: String, _ on: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28).background(Circle().fill(pane.colors.0.opacity(0.4)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            Toggle(title, isOn: on).labelsHidden().toggleStyle(.switch).tint(pane.colors.0)
        }
        .padding(12)
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

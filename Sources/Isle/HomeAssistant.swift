import SwiftUI
import Observation
import Security

enum Keychain {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.gabemcg.isle", kSecAttrAccount as String: key]
    }
    static func get(_ key: String) -> String {
        var q = query(key)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(data: d, encoding: .utf8) ?? ""
    }
    static func set(_ key: String, _ value: String) {
        SecItemDelete(query(key) as CFDictionary)
        guard !value.isEmpty else { return }
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
}

struct Entity: Identifiable, Equatable {
    let id: String
    var state = "unknown"
    var name = ""
    var brightness: Double?
    var modes: [String] = []
    var rgb: [Double]?
    var hs: [Double]?
    var kelvin: Int?
    var minKelvin = 2000
    var maxKelvin = 6500
    var domain: String { String(id.prefix { $0 != "." }) }
    var on: Bool { ["light", "switch", "fan", "input_boolean"].contains(domain) && state == "on" }
    var icon: String {
        switch domain {
        case "light": "lightbulb.fill"
        case "scene": "sparkles"
        case "script": "play.fill"
        case "fan": "fan.fill"
        default: "power"
        }
    }
}

@MainActor @Observable
final class HomeAssistant {
    static let defaultURL = "http://homeassistant.local:8123"
    var favorites: [String] = UserDefaults.standard.stringArray(forKey: "ha.favorites") ?? [] {
        didSet { UserDefaults.standard.set(favorites, forKey: "ha.favorites") }
    }
    var entities: [String: Entity] = [:]
    var catalog: [Entity] = []
    var status = "Not connected"
    var connected = false
    var editing = false
    /// Brightness or volume you're setting right now (0...1), shown until Home Assistant catches up.
    var held: [String: Double] = [:]
    /// The light under the pointer, which scrolling dims.
    @ObservationIgnored var hovered: String?
    @ObservationIgnored private var sent: [String: Date] = [:]
    @ObservationIgnored private var settling: [String: Task<Void, Never>] = [:]

    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var subscribeID = 0
    @ObservationIgnored private var catalogID = 0
    @ObservationIgnored private var noticeID = 0
    @ObservationIgnored private var playerListID = 0
    @ObservationIgnored private var playerID = 0
    @ObservationIgnored private var players: [String: (state: String, attributes: [String: Any])] = [:]
    @ObservationIgnored private var liveListID = 0
    @ObservationIgnored private var liveID = 0
    @ObservationIgnored private var liveIDs: [String] = []
    @ObservationIgnored private var live: [String: (state: String, attributes: [String: Any])] = [:]
    @ObservationIgnored private var eventsID = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var keepalive: Timer?
    @ObservationIgnored private var delay = 2.0

    var baseURL: String { UserDefaults.standard.string(forKey: "ha.url") ?? Self.defaultURL }

    func connect() {
        retry?.cancel()
        keepalive?.invalidate()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        connected = false
        let token = Keychain.get("ha.token")
        guard !token.isEmpty else { status = "Add your Home Assistant token in Settings"; return }
        guard var c = URLComponents(string: baseURL), c.host != nil else { status = "Invalid Home Assistant URL"; return }
        c.scheme = c.scheme == "http" ? "ws" : "wss"
        c.path = "/api/websocket"
        let task = URLSession.shared.webSocketTask(with: c.url!)
        task.maximumMessageSize = 32 << 20
        socket = task
        status = "Connecting…"
        task.resume()
        receive(task, token)
    }

    private func receive(_ task: URLSessionWebSocketTask, _ token: String) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === task else { return }
                switch result {
                case .failure: self.dropped("Can't reach Home Assistant")
                case .success(let msg):
                    if case .string(let text) = msg, let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                        self.handle(obj, token)
                    }
                    if self.socket === task { self.receive(task, token) }
                }
            }
        }
    }

    private func dropped(_ why: String) {
        status = why
        connected = false
        keepalive?.invalidate()
        socket = nil
        Services.shared.media.clearRemote()
        Services.shared.timers.clearHome()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.delay ?? 60), tolerance: .seconds(5))
            if !Task.isCancelled { self?.connect() }
        }
        delay = min(delay * 2, 300)
    }

    @discardableResult
    private func send(_ payload: [String: Any]) -> Int {
        var p = payload
        let id = nextID
        if p["type"] as? String != "auth" { p["id"] = id; nextID += 1 }
        if let d = try? JSONSerialization.data(withJSONObject: p) { socket?.send(.string(String(decoding: d, as: UTF8.self))) { _ in } }
        return id
    }

    private func subscribe() {
        if subscribeID != 0 { send(["type": "unsubscribe_events", "subscription": subscribeID]) }
        guard !favorites.isEmpty else { return }
        // Server-side filtering: only the pinned entities ever wake us up.
        subscribeID = send(["type": "subscribe_entities", "entity_ids": favorites])
    }

    private func handle(_ m: [String: Any], _ token: String) {
        switch m["type"] as? String {
        case "auth_required": send(["type": "auth", "access_token": token])
        case "auth_ok":
            connected = true
            status = "Connected"
            delay = 2
            nextID = 1
            subscribeID = 0
            subscribe()
            noticeID = send(["type": "persistent_notification/subscribe"])
            playerID = 0
            // Pushes the list of Music Assistant players now, and again only if it changes.
            playerListID = send(["type": "render_template", "template": "{{ integration_entities('music_assistant') | select('match', 'media_player') | list }}"])
            liveID = 0
            liveIDs = []
            liveListID = send(["type": "render_template", "template": "{{ (states.timer | map(attribute='entity_id') | list) + (states.calendar | map(attribute='entity_id') | list) }}"])
            let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let s = self.socket else { return }
                    s.sendPing { err in if err != nil { Task { @MainActor in if self.socket === s { self.connect() } } } }
                }
            }
            t.tolerance = 20
            RunLoop.main.add(t, forMode: .common)
            keepalive = t
        case "auth_invalid":
            status = "Home Assistant rejected the token"
            socket?.cancel()
            socket = nil
        case "event":
            if m["id"] as? Int == noticeID, let e = m["event"] as? [String: Any], e["type"] as? String != "current",
               let n = (e["notifications"] as? [String: [String: Any]])?["surface_hub_dev_deploy"], let text = n["message"] as? String {
                Services.shared.island.flash(Activity(icon: "display", title: "Hub deploy", detail: text, tint: .white, tab: .run), seconds: 6)
                return
            }
            if m["id"] as? Int == playerListID, let ids = (m["event"] as? [String: Any])?["result"] as? [String] {
                watchPlayers(ids)
                return
            }
            if m["id"] as? Int == playerID, let e = m["event"] as? [String: Any] {
                merge(e, into: &players) { Services.shared.media.remoteUpdate($0, state: $1, attributes: $2) }
                return
            }
            if m["id"] as? Int == liveListID, let ids = (m["event"] as? [String: Any])?["result"] as? [String] {
                watchLive(ids)
                return
            }
            if m["id"] as? Int == liveID, let e = m["event"] as? [String: Any] {
                var calendarsChanged = false
                merge(e, into: &live) { id, state, attributes in
                    if id.hasPrefix("timer.") { Services.shared.timers.update(id, state: state, attributes: attributes) }
                    else if id.hasPrefix("calendar.") {
                        Services.shared.agenda.entity(id, name: attributes["friendly_name"] as? String ?? id)
                        calendarsChanged = true
                    } else { Services.shared.hub.update(id, state: state, attributes: attributes) }
                }
                if calendarsChanged { Services.shared.agenda.refresh() }
                return
            }
            guard m["id"] as? Int == subscribeID, let e = m["event"] as? [String: Any] else { return }
            for (id, v) in e["a"] as? [String: [String: Any]] ?? [:] { apply(id, v, announce: false) }
            for (id, v) in e["c"] as? [String: [String: Any]] ?? [:] { apply(id, v["+"] as? [String: Any] ?? [:], announce: true) }
        case "result":
            if m["id"] as? Int == eventsID, let r = (m["result"] as? [String: Any])?["response"] as? [String: Any] {
                Services.shared.agenda.receive(r)
                return
            }
            guard m["id"] as? Int == catalogID, let list = m["result"] as? [[String: Any]] else { return }
            let wanted: Set<String> = ["light", "switch", "scene", "script", "fan", "input_boolean"]
            catalog = list.compactMap { s in
                guard let id = s["entity_id"] as? String else { return nil }
                var e = Entity(id: id)
                e.name = (s["attributes"] as? [String: Any])?["friendly_name"] as? String ?? id
                return wanted.contains(e.domain) ? e : nil
            }.sorted {
                let order = ["light", "scene", "script", "fan", "input_boolean", "switch"]
                let a = order.firstIndex(of: $0.domain) ?? 9, b = order.firstIndex(of: $1.domain) ?? 9
                return a != b ? a < b : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        default: break
        }
    }

    private func watchPlayers(_ ids: [String]) {
        if playerID != 0 { send(["type": "unsubscribe_events", "subscription": playerID]) }
        players = [:]
        Services.shared.media.clearRemote()
        playerID = ids.isEmpty ? 0 : send(["type": "subscribe_entities", "entity_ids": ids])
    }

    private func watchLive(_ ids: [String]) {
        guard liveID == 0 || ids != liveIDs else { return }
        if liveID != 0 { send(["type": "unsubscribe_events", "subscription": liveID]) }
        liveIDs = ids
        live = [:]
        liveID = send(["type": "subscribe_entities", "entity_ids": ids + [HubDev.sensor, HubDev.cleanArmed]])
    }

    /// Merges Home Assistant's compressed add/change diffs into each entity's full attributes.
    private func merge(_ e: [String: Any], into store: inout [String: (state: String, attributes: [String: Any])],
                       changed: (String, String, [String: Any]) -> Void) {
        var touched: Set<String> = []
        for (id, v) in e["a"] as? [String: [String: Any]] ?? [:] {
            store[id] = (v["s"] as? String ?? "", v["a"] as? [String: Any] ?? [:])
            touched.insert(id)
        }
        for (id, diff) in e["c"] as? [String: [String: Any]] ?? [:] {
            var p = store[id] ?? ("", [:])
            if let plus = diff["+"] as? [String: Any] {
                p.state = plus["s"] as? String ?? p.state
                p.attributes.merge(plus["a"] as? [String: Any] ?? [:]) { $1 }
            }
            for key in (diff["-"] as? [String: Any])?["a"] as? [String] ?? [] { p.attributes[key] = nil }
            store[id] = p
            touched.insert(id)
        }
        for id in touched {
            if let p = store[id] { changed(id, p.state, p.attributes) }
        }
    }

    func fetchEvents(_ calendars: [String], from: String, to: String) {
        guard connected else { return }
        eventsID = send(["type": "call_service", "domain": "calendar", "service": "get_events", "return_response": true,
                         "service_data": ["start_date_time": from, "end_date_time": to], "target": ["entity_id": calendars]])
    }

    /// A service call with no target entity.
    func run(_ domain: String, _ service: String, _ data: [String: Any]) {
        guard connected else { return }
        send(["type": "call_service", "domain": domain, "service": service, "service_data": data])
    }

    private func apply(_ id: String, _ v: [String: Any], announce: Bool) {
        var e = entities[id] ?? Entity(id: id, name: id)
        let old = e.state
        if let s = v["s"] as? String { e.state = s }
        if let a = v["a"] as? [String: Any] {
            if let n = a["friendly_name"] as? String { e.name = n }
            if a.keys.contains("brightness") { e.brightness = (a["brightness"] as? NSNumber).map { $0.doubleValue / 255 } }
            if let m = a["supported_color_modes"] as? [String] { e.modes = m }
            // These go null while the light is off.
            if a.keys.contains("rgb_color") { e.rgb = (a["rgb_color"] as? [NSNumber])?.map(\.doubleValue) }
            if a.keys.contains("hs_color") { e.hs = (a["hs_color"] as? [NSNumber])?.map(\.doubleValue) }
            if a.keys.contains("color_temp_kelvin") { e.kelvin = (a["color_temp_kelvin"] as? NSNumber)?.intValue }
            if let k = a["min_color_temp_kelvin"] as? NSNumber { e.minKelvin = k.intValue }
            if let k = a["max_color_temp_kelvin"] as? NSNumber { e.maxKelvin = k.intValue }
        }
        entities[id] = e
        if announce, old != e.state, ["on", "off"].contains(e.state), ["light", "switch", "fan"].contains(e.domain) {
            Services.shared.island.flash(Activity(icon: e.icon, title: e.name, detail: "Turned \(e.state)", tint: e.on ? .yellow : .gray), seconds: 2)
        }
    }

    func loadCatalog() { if connected { catalogID = send(["type": "get_states"]) } }

    func setFavorite(_ id: String, _ on: Bool) {
        if on { if !favorites.contains(id) { favorites.append(id) } } else { favorites.removeAll { $0 == id } }
        if connected { subscribe() }
    }

    func setEditing(_ on: Bool) {
        editing = on
        Services.shared.island.pinned = on  // don't collapse mid-edit
        if on { loadCatalog() } else { catalog = [] }  // thousands of states; don't keep them
    }

    func move(_ id: String, by step: Int) {
        guard let i = favorites.firstIndex(of: id), favorites.indices.contains(i + step) else { return }
        favorites.swapAt(i, i + step)
    }

    func tap(_ e: Entity) {
        let service = ["scene", "script"].contains(e.domain) ? "turn_on" : "toggle"
        call(e.domain, service, e.id)
    }

    @ObservationIgnored private var adjusted = Date.distantPast

    /// Light changes from a drag: a few a second while it moves, then where it ended.
    func adjust(_ id: String, _ data: [String: Any], final: Bool) {
        guard final || Date.now.timeIntervalSince(adjusted) > 0.2 else { return }
        adjusted = .now
        call("light", "turn_on", id, data)
    }

    /// Sets a light's brightness or a speaker's volume from a drag or a scroll: a few calls a second
    /// while it moves, and one more where it comes to rest.
    func set(_ id: String, to level: Double) {
        let light = id.hasPrefix("light.")
        let v = min(1, max(light ? 0.01 : 0, level))
        held[id] = v
        let send = { [weak self] in
            guard let self else { return }
            self.sent[id] = .now
            if light { self.call("light", "turn_on", id, ["brightness_pct": Int((v * 100).rounded())]) }
            else { self.call("media_player", "volume_set", id, ["volume_level": v]) }
        }
        if Date.now.timeIntervalSince(sent[id] ?? .distantPast) > 0.2 { send() }
        settling[id]?.cancel()
        settling[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            send()
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.held[id] = nil }
        }
    }

    /// Where a light is, or is being taken.
    func level(_ e: Entity) -> Double { held[e.id] ?? (e.on ? e.brightness ?? 1 : 0) }

    func call(_ domain: String, _ service: String, _ id: String, _ data: [String: Any] = [:]) {
        guard connected else { return }
        send(["type": "call_service", "domain": domain, "service": service, "service_data": data, "target": ["entity_id": id]])
    }
}

struct HomeTab: View {
    private var ha: HomeAssistant { Services.shared.home }
    private var editing: Bool { ha.editing }
    @State private var search = ""
    @State private var adjusting: String?
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        if !ha.connected {
            Hint(icon: "house", text: ha.status, button: "Open Settings") { NotificationCenter.default.post(name: .openSettings, object: nil) }
        } else if let id = adjusting, let light = ha.entities[id] {
            LightPanel(light: light) { adjusting = nil }
        } else {
            VStack(spacing: 6) {
                if editing {
                    HStack {
                        TextField("Search to add lights, scenes, scripts", text: $search).textFieldStyle(.roundedBorder)
                        Button("Done") { search = ""; ha.setEditing(false) }.buttonStyle(PillButtonStyle(tint: Tab.home.accent))
                    }
                    .controlSize(.small)
                }
                ScrollView {
                    if editing { editor } else { tiles }
                }
                .scrollIndicators(.never)
            }
            .onDisappear { if editing { ha.setEditing(false) } }
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(ha.favorites.compactMap { ha.entities[$0] }) { e in
                Group {
                    if e.dimmable && e.state != "unavailable" {
                        LightTile(light: e) { adjusting = e.id }
                    } else {
                        plain(e)
                    }
                }
                .contextMenu {
                    if e.dimmable {
                        Button(e.hasColor ? "Color and brightness…" : "Brightness…") { adjusting = e.id }
                        ForEach([10, 25, 50, 75, 100], id: \.self) { p in
                            Button("\(p)% brightness") { ha.call("light", "turn_on", e.id, ["brightness_pct": p]) }
                        }
                        Divider()
                    }
                    Button("Move earlier") { ha.move(e.id, by: -1) }
                    Button("Move later") { ha.move(e.id, by: 1) }
                    Button("Unpin") { ha.setFavorite(e.id, false) }
                }
            }
            Button { search = ""; ha.setEditing(true) } label: {
                Label("Edit pins", systemImage: "plus").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4])))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func plain(_ e: Entity) -> some View {
        Button { ha.tap(e) } label: {
            HStack(spacing: 8) {
                Image(systemName: e.icon).font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill((e.on ? Color.black : tint(e.domain)).opacity(e.on ? 0.15 : 0.4)))
                Text(e.name).font(.system(size: 11, weight: .semibold)).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(9)
            .frame(height: 50)
            .modifier(Tile(on: e.on))
        }
        .buttonStyle(.plain)
        .opacity(e.state == "unavailable" ? 0.4 : 1)
    }

    private func tint(_ domain: String) -> Color {
        switch domain {
        case "scene": Color(0x9B5CF6)
        case "script": Color(0x2F7BF5)
        case "fan": Color(0x14A8B5)
        default: Color(0xF29F3D)
        }
    }

    /// Pinned first (tap to remove), then everything else that matches (tap to add).
    private var editor: some View {
        let names = Dictionary(ha.catalog.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let others = ha.catalog.filter { !ha.favorites.contains($0.id) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search)) }
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(ha.favorites, id: \.self) { id in chip(names[id] ?? id, "minus.circle.fill", .red, id) { ha.setFavorite(id, false) } }
            ForEach(others.prefix(80)) { e in chip(e.name, "plus.circle", .green, e.id) { ha.setFavorite(e.id, true) } }
        }
    }

    private func chip(_ name: String, _ icon: String, _ tint: Color, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11)).padding(.horizontal, 7).frame(height: 26)
            .modifier(Tile())
        }
        .buttonStyle(.plain)
        .help(id)
    }
}

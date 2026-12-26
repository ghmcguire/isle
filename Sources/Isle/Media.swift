import SwiftUI
import AppKit
import Observation

/// Whatever is playing anywhere on the Mac: Spotify in a browser tab, the desktop app, YouTube, Music.
/// The helper pushes changes, so nothing polls.
struct Track {
    var title = ""
    var artist = ""
    var playing = false
    var duration = 0.0
    var position = 0.0
    var stamp = Date.now
    var art: NSImage?
    var backdrop: NSImage?   // tiny copy, blurred by the view: cheap to keep and to draw
    var artURL = ""
    var contentID = ""
    var tint = NSColor.white
    var volume: Double?   // speakers only; this Mac's is read from Core Audio

    mutating func setArt(_ image: NSImage?) {
        art = image.map { Self.scaled($0, 160) }
        backdrop = image.map { Self.scaled($0, 32) }
        tint = backdrop.map(CoverColor.pick) ?? .white
    }

    private static func scaled(_ img: NSImage, _ side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { r in img.draw(in: r); return true }
    }

    func elapsed(at date: Date) -> Double {
        let p = position + (playing ? max(0, date.timeIntervalSince(stamp)) : 0)
        return duration > 0 ? min(duration, p) : p
    }
}

/// Everything that's playing: this Mac (browser extension or system Now Playing) and Music Assistant players.
/// All sources push changes, so nothing polls.
@MainActor @Observable
final class Media {
    static let localID = "local"
    var local = Track()
    var remote: [String: Track] = [:]
    var names: [String: String] = [:]
    var picked: String?
    var bundle = ""
    var unavailable = false
    /// True while the browser extension has a track; it wins over the system-wide helper.
    @ObservationIgnored private var fromBrowser = false
    @ObservationIgnored private var artURL = ""
    @ObservationIgnored private var browserApp = ""
    @ObservationIgnored private var host = ""   // the bridge whose track is showing

    /// Manual choice first, then whatever is actually playing, then whatever has a track.
    var sourceID: String {
        if let p = picked, p == Self.localID ? !local.title.isEmpty : remote[p]?.title.isEmpty == false { return p }
        if local.playing { return Self.localID }
        if let r = remote.keys.sorted().first(where: { remote[$0]!.playing }) { return r }
        if !local.title.isEmpty { return Self.localID }
        return remote.keys.sorted().first { !remote[$0]!.title.isEmpty } ?? Self.localID
    }
    var current: Track { sourceID == Self.localID ? local : remote[sourceID] ?? local }
    var sources: [(id: String, name: String)] {
        (local.title.isEmpty ? [] : [(Self.localID, "This Mac")])
            + remote.filter { !$0.value.title.isEmpty }.keys.sorted().map { ($0, names[$0] ?? $0) }
    }
    var sourceName: String { sourceID == Self.localID ? "This Mac" : names[sourceID] ?? sourceID }
    var title: String { current.title }
    var artist: String { current.artist }
    var playing: Bool { current.playing }
    var art: NSImage? { current.art }
    func art(of id: String) -> NSImage? { id == Self.localID ? local.art : remote[id]?.art }
    var tint: Color { Color(nsColor: current.tint) }
    var duration: Double { current.duration }

    // MARK: Music Assistant

    func remoteUpdate(_ id: String, state: String, attributes a: [String: Any]) {
        var t = remote[id] ?? Track()
        let oldTitle = t.title
        names[id] = a["friendly_name"] as? String ?? id
        let active = state == "playing" || state == "paused"
        t.title = active ? a["media_title"] as? String ?? "" : ""
        t.artist = a["media_artist"] as? String ?? ""
        t.contentID = a["media_content_id"] as? String ?? ""
        t.playing = state == "playing"
        t.volume = (a["volume_level"] as? NSNumber)?.doubleValue
        t.duration = (a["media_duration"] as? NSNumber)?.doubleValue ?? 0
        t.position = (a["media_position"] as? NSNumber)?.doubleValue ?? 0
        t.stamp = (a["media_position_updated_at"] as? String).flatMap(Self.date) ?? .now
        let path = active ? a["entity_picture"] as? String ?? "" : ""
        let changedArt = path != t.artURL
        if changedArt { t.artURL = path; t.setArt(nil) }
        remote[id] = t
        if changedArt, !path.isEmpty { loadRemoteArt(id, path) }
        if t.playing && !t.title.isEmpty && t.title != oldTitle {
            Services.shared.island.flash(Activity(icon: "hifispeaker.fill", title: t.title, detail: "\(t.artist) · \(names[id]!)", tint: .white, tab: .music, cover: id))
        }
    }

    func clearRemote() { remote = [:] }

    private static func date(_ s: String) -> Date? {
        ISO8601DateFormatter().date(from: s.replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression))
    }

    private func loadRemoteArt(_ id: String, _ path: String) {
        // Home Assistant's own proxy path, or an HTTPS cover.
        guard let url = path.hasPrefix("/") ? URL(string: Services.shared.home.baseURL + path) : URL(string: path),
              path.hasPrefix("/") || url.scheme == "https" else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url), let img = NSImage(data: data), remote[id]?.artURL == path else { return }
            remote[id]?.setArt(img)
        }
    }

    private func call(_ service: String, _ data: [String: Any] = [:]) {
        Services.shared.home.call("media_player", service, sourceID, data)
    }

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var failures = 0

    func start() {
        DistributedNotificationCenter.default().addObserver(forName: BrowserHost.state, object: nil, queue: .main) { [weak self] note in
            let json = note.userInfo?["json"] as? String
            let app = note.userInfo?["browser"] as? String ?? ""
            let from = note.userInfo?["host"] as? String ?? ""
            MainActor.assumeIsolated { self?.bridge(from, app, json) }
        }
        startHelper()
        // A browser bridge may already be running from before we launched: ask what's playing.
        DistributedNotificationCenter.default().postNotificationName(BrowserHost.command, object: nil, userInfo: ["command": "refresh"], deliverImmediately: true)
    }

    /// Another profile's bridge may only take over if it is playing and the current one isn't.
    private func bridge(_ from: String, _ app: String, _ json: String?) {
        if from != host && fromBrowser {
            let playing = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["playing"] as? Bool ?? false
            guard playing || (!local.playing && json != nil) else { return }
        }
        host = from
        browserApp = app
        browser(json)
    }

    private func browser(_ json: String?) {
        guard let json, let j = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              !(j["title"] as? String ?? "").isEmpty else {
            if fromBrowser {
                fromBrowser = false
                local = Track()
                artURL = ""
                send("refresh")
                DistributedNotificationCenter.default().postNotificationName(BrowserHost.command, object: nil, userInfo: ["command": "refresh"], deliverImmediately: true)
            }
            return
        }
        fromBrowser = true
        apply(j)
        let url = j["art"] as? String ?? ""
        guard url != artURL else { return }
        artURL = url
        local.setArt(nil)
        // Only the players' own image hosts, over HTTPS.
        guard let u = URL(string: url), u.scheme == "https", let host = u.host,
              ["scdn.co", "spotifycdn.com", "ytimg.com", "googleusercontent.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return }
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: u), url == artURL, let img = NSImage(data: data) else { return }
            local.setArt(img)
        }
    }

    private func command(_ c: String) {
        if fromBrowser {
            DistributedNotificationCenter.default().postNotificationName(BrowserHost.command, object: nil, userInfo: ["command": c, "to": host], deliverImmediately: true)
        } else {
            send(c)
        }
    }

    private func startHelper() {
        guard let script = Bundle.main.path(forResource: "nowplaying", ofType: "pl"),
              let lib = Bundle.main.path(forResource: "libnowplaying", ofType: "dylib") else { unavailable = true; return }
        let p = Process(), out = Pipe(), stdin = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [script, lib]
        p.standardOutput = out
        p.standardInput = stdin
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(data) } }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.died() } }
        }
        do { try p.run() } catch { unavailable = true; return }
        process = p
        input = stdin.fileHandleForWriting
    }

    private func died() {
        process = nil
        input = nil
        local.playing = false
        failures += 1
        guard failures < 5 else { unavailable = true; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(failures) * 5) { MainActor.assumeIsolated { self.startHelper() } }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer = Data(buffer[buffer.index(after: nl)...])
            if !fromBrowser, let j = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { apply(j) }
        }
    }

    private func apply(_ j: [String: Any]) {
        let newTitle = j["title"] as? String ?? ""
        let changed = newTitle != local.title && !newTitle.isEmpty
        local.title = newTitle
        local.artist = j["artist"] as? String ?? ""
        local.playing = j["playing"] as? Bool ?? false
        local.duration = (j["duration"] as? NSNumber)?.doubleValue ?? 0
        local.position = (j["elapsed"] as? NSNumber)?.doubleValue ?? 0
        local.stamp = .now
        bundle = j["bundle"] as? String ?? (fromBrowser ? browserApp : "")
        if !fromBrowser, let b64 = j["art"] as? String {
            local.setArt(Data(base64Encoded: b64).flatMap(NSImage.init(data:)))
        }
        if changed && local.playing { Services.shared.island.flash(Activity(icon: "music.note", title: local.title, detail: local.artist, tint: .white, tab: .music, cover: Self.localID)) }
    }

    private func send(_ s: String) { try? input?.write(contentsOf: Data((s + "\n").utf8)) }
    private var isRemote: Bool { sourceID != Self.localID }
    func toggle() { isRemote ? call("media_play_pause") : command("toggle") }
    func next() { isRemote ? call("media_next_track") : command("next") }
    func previous() { isRemote ? call("media_previous_track") : command("prev") }

    // MARK: Volume, of whichever thing is playing: a speaker, or this Mac

    var volume: Double {
        guard isRemote, let v = current.volume else { return Volume.level ?? 0 }
        return Services.shared.home.held[sourceID] ?? v
    }

    func setVolume(_ v: Double) {
        if isRemote && current.volume != nil { Services.shared.home.set(sourceID, to: v) }
        else { Volume.set(Float(v)) }
    }

    /// The swipe gesture. A speaker only takes it while it's actually playing.
    func changeVolume(by step: Double) {
        guard isRemote, current.playing, current.volume != nil else { return Volume.change(by: Float(step)) }
        setVolume(volume + step)
        Volume.show(volume, on: sourceName)
    }

    func seek(_ t: Double) {
        if isRemote {
            call("media_seek", ["seek_position": t])
            remote[sourceID]?.position = t
            remote[sourceID]?.stamp = .now
        } else {
            command("seek \(Int(t))")
            local.position = t
            local.stamp = .now
        }
    }

    /// Opens the song that's playing, or web Spotify if nothing is.
    func open() {
        if isRemote {
            // A Spotify id opens the track itself; anything else only Home Assistant knows about.
            let id = current.contentID.range(of: "spotify(://|:)track(/|:)[A-Za-z0-9]+", options: .regularExpression)
                .flatMap { current.contentID[$0].split { $0 == "/" || $0 == ":" }.last }
            let link = id.map { "https://open.spotify.com/track/\($0)" } ?? Services.shared.home.baseURL
            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
            return
        }
        if fromBrowser { command("show"); command("song") }
        let app = bundle.hasPrefix("com.apple.WebKit") ? "com.apple.Safari" : bundle
        if !app.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } else {
            NSWorkspace.shared.open(URL(string: "https://open.spotify.com")!)
        }
    }
}

/// The cover's most vivid hue. Green and orange are left out: macOS uses them for camera and mic.
enum CoverColor {
    static func pick(_ image: NSImage) -> NSColor {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var weight = [CGFloat](repeating: 0, count: 18), saturation = weight, hues = weight
        for i in stride(from: 0, to: pixels.count, by: 4) {
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            NSColor(deviceRed: CGFloat(pixels[i]) / 255, green: CGFloat(pixels[i + 1]) / 255, blue: CGFloat(pixels[i + 2]) / 255, alpha: 1)
                .getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            let orange = h > 0.03 && h < 0.12, green = h > 0.19 && h < 0.47
            guard s > 0.25, v > 0.25, !orange, !green else { continue }
            let bin = min(17, Int(h * 18)), w = s * v
            weight[bin] += w
            saturation[bin] += s * w
            hues[bin] += h * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 4 else { return .white }
        return NSColor(deviceHue: hues[best] / weight[best], saturation: min(0.65, saturation[best] / weight[best]), brightness: 1, alpha: 1)
    }
}

struct Artwork: View {
    var size: CGFloat, radius: CGFloat
    var body: some View {
        Group {
            if let art = Services.shared.media.art { Image(nsImage: art).resizable().aspectRatio(contentMode: .fill) }
            else { Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.1)) }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// The cover, blown up and blurred. Fades to black at the top so it melts into the real notch.
struct Backdrop: View {
    var art: NSImage
    var size: CGSize
    var notch: CGFloat
    var body: some View {
        Image(nsImage: art).resizable().interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(width: size.width, height: size.height)
            .blur(radius: 30, opaque: true)
            .saturation(1.4)
            .overlay(Color.black.opacity(0.42))
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                         .init(color: .clear, location: notch * 0.5 / max(size.height, 1)),
                                         .init(color: .black, location: min(1, notch * 2.6 / max(size.height, 1)))],
                                 startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
    }
}

func timestamp(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

struct MusicTab: View {
    private var media: Media { Services.shared.media }
    @State private var scrub: Double?   // fraction while dragging
    @State private var dragged = 0

    var body: some View {
        if media.title.isEmpty {
            Hint(icon: "music.note", text: media.unavailable ? "Now Playing isn't available on this macOS version" : "Nothing playing", button: "Open Spotify") { media.open() }
        } else {
            HStack(spacing: 18) {
                Color.clear.frame(width: 118, height: 118)  // the floating cover sits here
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(media.title).font(.system(size: 17, weight: .bold, design: .rounded)).lineLimit(1)
                            Text(media.artist).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        sourceMenu
                    }
                    progress
                    HStack(spacing: 34) {
                        control("backward.fill", 18) { media.previous() }
                        control(media.playing ? "pause.fill" : "play.fill", 24) { media.toggle() }
                        control("forward.fill", 18) { media.next() }
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .trailing) { volume }
                }
            }
        }
    }

    private var sourceMenu: some View {
        Menu {
            Button("Automatic") { media.picked = nil }
            Divider()
            ForEach(media.sources, id: \.id) { s in Button(s.name) { media.picked = s.id } }
        } label: {
            Label(media.sourceName, systemImage: media.sourceID == Media.localID ? "laptopcomputer" : "hifispeaker.fill")
                .font(.system(size: 10, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    /// Re-read once a second while the page is open, so the volume keys show up here too.
    private var volume: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let _ = dragged   // redraw as you drag instead of at the next tick
            let v = media.volume
            HStack(spacing: 6) {
                Image(systemName: v == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 10)).frame(width: 15)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        Capsule().fill(media.tint).frame(width: g.size.width * v)
                    }
                    .frame(height: 5).frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { media.setVolume(max(0, min(1, $0.location.x / g.size.width))); dragged += 1 })
                }
                .frame(width: 92, height: 16)
            }
            .foregroundStyle(.white.opacity(0.75))
            .help("\(media.sourceName) volume: \(Int((v * 100).rounded()))%")
        }
    }

    private var progress: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !media.playing)) { t in
            let track = media.current
            let total = track.duration
            let position = scrub.map { $0 * total } ?? track.elapsed(at: t.date)
            HStack(spacing: 8) {
                Text(timestamp(position)).frame(minWidth: 30, alignment: .leading)
                GeometryReader { g in
                    let fraction = total > 0 ? min(1, position / total) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        Capsule().fill(media.tint).frame(width: g.size.width * fraction)
                    }
                    .frame(height: scrub == nil ? 5 : 8).frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in if total > 0 { scrub = max(0, min(1, v.location.x / g.size.width)) } }
                        .onEnded { _ in if let s = scrub { media.seek(s * total) }; scrub = nil })
                }
                .frame(height: 14)
                Text(total > 0 ? timestamp(total) : "LIVE").frame(minWidth: 30, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
        }
    }

    private func control(_ icon: String, _ size: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: size)).frame(width: 34, height: 30).contentShape(Rectangle()).contentTransition(.symbolEffect(.replace)) }
            .buttonStyle(.plain)
    }
}

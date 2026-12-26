import SwiftUI
import AppKit
import Observation

/// `Isle agent <app> <working|waiting|done|tool>`: called from AI app hooks with their JSON on stdin.
enum AgentHook {
    static func run(_ args: [String]) {
        let app = args.first ?? "agent", state = args.count > 1 ? args[1] : "working"
        let input = isatty(0) == 0 ? FileHandle.standardInput.readDataToEndOfFile() : Data()
        let j = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
        let dir = j["cwd"] as? String ?? (j["workspacePaths"] as? [String])?.first ?? FileManager.default.currentDirectoryPath
        let session = j["session_id"] as? String ?? j["conversationId"] as? String ?? dir
        // Only the project folder name and state leave the hook, never prompts or tool input.
        DistributedNotificationCenter.default().postNotificationName(.init("dev.gabemcg.isle.event"), object: nil,
            userInfo: ["agent": app, "state": state, "id": "\(app):\(session)", "project": (dir as NSString).lastPathComponent], deliverImmediately: true)
        // Antigravity requires JSON back; Claude and Freebuff treat silence as "carry on".
        if app == "antigravity" { print(state == "done" ? #"{"decision":""}"# : "{}") }
    }
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    var app: String
    var project: String
    var state: String
    var updated = Date.now
    var name: String { ["claude": "Claude", "antigravity": "Antigravity", "freebuff": "Freebuff"][app] ?? app.capitalized }
}

/// Each agent's own app icon and colour, so you can tell who it is at a glance.
@MainActor
enum AgentStyle {
    private static let bundles = ["claude": "com.anthropic.claudefordesktop", "antigravity": "com.google.antigravity", "freebuff": "com.freebuff.desktop"]
    private static var icons: [String: NSImage] = [:]

    static func color(_ app: String) -> Color {
        switch app {
        case "claude": Color(0xD97757)
        case "antigravity": Color(0x4E8CFF)
        case "freebuff": Color(0xA9C49A)   // its sage, kept well away from the camera light's green
        default: .purple
        }
    }

    static func url(_ app: String) -> URL? {
        bundles[app].flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    }

    /// Read from the installed app, once.
    static func icon(_ app: String) -> NSImage? {
        if let i = icons[app] { return i }
        guard let url = url(app) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        icons[app] = i
        return i
    }
}

struct AgentIcon: View {
    var app: String
    var size: CGFloat
    var body: some View {
        Group {
            // macOS icons carry their own margin, so draw them a touch larger than the slot.
            if let i = AgentStyle.icon(app) { Image(nsImage: i).resizable().frame(width: size * 1.16, height: size * 1.16) }
            else { Image(systemName: "sparkles").font(.system(size: size * 0.7, weight: .semibold)).foregroundStyle(AgentStyle.color(app)) }
        }
        .frame(width: size, height: size)
    }
}

@MainActor @Observable
final class Agents {
    var sessions: [AgentSession] = []
    @ObservationIgnored private var expiry: [String: Task<Void, Never>] = [:]
    var active: [AgentSession] { sessions.filter { $0.state != "done" } }
    var waiting: Bool { sessions.contains { $0.state == "waiting" } }
    /// The one the island speaks for: whoever needs you, else the latest to do something.
    var lead: AgentSession? { active.first { $0.state == "waiting" } ?? active.first }

    func handle(_ i: [String: String]) {
        guard let app = i["agent"], let id = i["id"], var state = i["state"] else { return }
        if state == "tool" { state = "working" }
        let previous = sessions.first { $0.id == id }?.state
        // Claude also sends an idle "notification" after finishing; that isn't a request for help.
        if state == "waiting" && previous == "done" { return }
        let s = AgentSession(id: id, app: app, project: i["project"] ?? "", state: state)
        sessions.removeAll { $0.id == id }
        sessions.insert(s, at: 0)
        sessions = Array(sessions.prefix(8))
        if state != previous { announce(s) }

        expiry[id]?.cancel()
        guard state != "done" else { return }
        // Freebuff has no "stop" hook yet, so silence means finished. Others get a generous safety net.
        let quiet = app == "freebuff"
        expiry[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(quiet ? 90 : 3600), tolerance: .seconds(5))
            guard !Task.isCancelled, let self, let n = self.sessions.firstIndex(where: { $0.id == id }) else { return }
            self.sessions[n].state = "done"
            if quiet { self.announce(self.sessions[n]) }
        }
    }

    private func announce(_ s: AgentSession) {
        let (icon, text): (String, String) = switch s.state {
        case "waiting": ("hand.raised.fill", "needs you")
        case "done": ("checkmark.circle.fill", s.app == "freebuff" ? "went quiet" : "finished")
        default: ("sparkles", "is working")
        }
        Services.shared.island.flash(Activity(icon: icon, title: "\(s.name) \(text)", detail: s.project, tint: AgentStyle.color(s.app), tab: .dev, agent: s.app),
                                     seconds: s.state == "working" ? 1.6 : 5)
    }

    func open(_ s: AgentSession) {
        let url = AgentStyle.url(s.app) ?? URL(fileURLWithPath: "/Applications/\(s.name).app")
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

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

@MainActor @Observable
final class Agents {
    var sessions: [AgentSession] = []
    @ObservationIgnored private var expiry: [String: Task<Void, Never>] = [:]
    var active: [AgentSession] { sessions.filter { $0.state != "done" } }
    var waiting: Bool { sessions.contains { $0.state == "waiting" } }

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
        let (icon, text, tint): (String, String, Color) = switch s.state {
        case "waiting": ("hand.raised.fill", "needs you", .pink)
        case "done": ("checkmark.circle.fill", s.app == "freebuff" ? "went quiet" : "finished", .green)
        default: ("sparkles", "is working", .purple)
        }
        Services.shared.island.flash(Activity(icon: icon, title: "\(s.name) \(text)", detail: s.project, tint: tint, tab: .dev),
                                     seconds: s.state == "working" ? 1.6 : 5)
    }

    func open(_ s: AgentSession) {
        let bundles = ["claude": "com.anthropic.claudefordesktop", "antigravity": "com.google.antigravity", "freebuff": "com.freebuff.app"]
        let url = bundles[s.app].flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            ?? URL(fileURLWithPath: "/Applications/\(s.name).app")
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

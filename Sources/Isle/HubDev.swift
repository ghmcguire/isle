import SwiftUI
import AppKit
import Observation

/// The Surface Hub's Dev screen, mirrored: the same three project cards, buttons and rules, fed by the
/// same `sensor.deskpanel` and pressing the same Home Assistant scripts.
@MainActor @Observable
final class HubDev {
    static let sensor = "sensor.deskpanel"
    static let cleanArmed = "input_boolean.deskpanel_clean_armed"

    struct JobButton: Codable, Identifiable {
        var id: String { job }
        let job: String, label: String
    }
    struct Project: Codable {
        let name: String
        let jobs: [JobButton]
    }
    /// Which cards to show. Names must match the `project` field deskpanel reports.
    static let projects: [Project] = (try? Data(contentsOf: URL(fileURLWithPath: NSHomeDirectory() + "/.config/isle/hubdev.json")))
        .flatMap { try? JSONDecoder().decode([Project].self, from: $0) } ?? []

    var online = false
    var attributes: [String: Any] = [:]
    var armed = false
    var pending: String?
    var dismissed: Set<String> = []
    var cooldownUntil = Date.distantPast
    @ObservationIgnored private var seenFinish: Int?

    var jobs: [String: [String: Any]] { attributes["jobs"] as? [String: [String: Any]] ?? [:] }
    func state(_ job: String) -> String { jobs[job]?["state"] as? String ?? "idle" }
    static func isBuild(_ job: String) -> Bool { !job.hasSuffix("_start") && !job.hasSuffix("_stop") }
    var buildRunning: Bool { (pending.map(Self.isBuild) ?? false) || jobs.keys.contains { Self.isBuild($0) && state($0) == "running" } }
    /// Running builds (services like Bridge stay up for hours, so they aren't "activity").
    var runningBuilds: [String] { jobs.keys.filter { Self.isBuild($0) && state($0) == "running" } }
    var androidDevices: [(serial: String, name: String)] {
        let list = (attributes["devices"] as? [String: Any])?["android_devices"] as? [[String: Any]] ?? []
        return list.compactMap { d in
            guard let s = d["serial"] as? String, !s.isEmpty else { return nil }
            return (s, d["name"] as? String ?? s)
        }
    }

    func enabled(_ job: String) -> Bool {
        guard online else { return false }
        if job == "clean" && armed { return true }
        if Self.isBuild(job) { return !buildRunning && Date.now >= cooldownUntil }
        if job.hasSuffix("_stop") { return state(job.replacingOccurrences(of: "_stop", with: "_start")) == "running" }
        return state(job) != "running" && pending != job
    }

    func update(_ entity: String, state s: String, attributes a: [String: Any]) {
        if entity == Self.cleanArmed { armed = s == "on"; return }
        online = !["unavailable", "unknown", ""].contains(s)
        guard online else { return }
        attributes = a
        if let p = pending, state(p) == "running" { pending = nil }
        guard let last = a["last_finished"] as? [String: Any], let at = last["finished"] as? Int else { seenFinish = seenFinish ?? 0; return }
        defer { seenFinish = at }
        guard let before = seenFinish, before != at else { return }  // not news on first connect
        if pending == last["name"] as? String { pending = nil }
        if Self.isBuild(last["name"] as? String ?? "") { cooldownUntil = Date(timeIntervalSince1970: Double(at) + 15) }
        let ok = last["state"] as? String == "succeeded"
        Services.shared.island.flash(Activity(icon: ok ? "checkmark.circle.fill" : "xmark.octagon.fill",
                                              title: "\(last["label"] as? String ?? "Job") \(ok ? "succeeded" : "failed")",
                                              detail: ok ? last["project"] as? String ?? "" : last["note"] as? String ?? "",
                                              tint: ok ? .green : .red, tab: .run), seconds: 5)
    }

    func press(_ job: String, device: String? = nil) {
        let ha = Services.shared.home
        if let device { ha.run("script", "deskpanel_\(job)", ["device": device]) }
        else { ha.call("script", "turn_on", "script.deskpanel_\(job)") }
        // Clean's first tap only arms it; a stop finishes at once.
        guard !job.hasSuffix("_stop"), job != "clean" || armed else { return }
        pending = job
        Task { try? await Task.sleep(for: .seconds(15)); if pending == job { pending = nil } }
    }

    func openLog(_ job: String) {
        let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/deskpanel/\(job).log")
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.open(url) }
    }
}

struct HubDevTab: View {
    private var hub: HubDev { Services.shared.hub }

    var body: some View {
        if !Services.shared.home.connected {
            Hint(icon: "house", text: Services.shared.home.status, button: "Open Settings") { NotificationCenter.default.post(name: .openSettings, object: nil) }
        } else if !hub.online {
            Hint(icon: "laptopcomputer.slash", text: "Home Assistant can't reach deskpanel on this Mac")
        } else if HubDev.projects.isEmpty {
            Hint(icon: "doc.badge.gearshape", text: "Describe your projects in ~/.config/isle/hubdev.json (see the README)")
        } else {
            HStack(alignment: .top, spacing: 8) {
                ForEach(HubDev.projects, id: \.name) { p in card(p.name, p.jobs) }
            }
        }
    }

    private func card(_ name: String, _ jobs: [HubDev.JobButton]) -> some View {
        let info = (hub.attributes["projects"] as? [String: [String: Any]])?[name] ?? [:]
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(.system(size: 10)).foregroundStyle(Color(0x5AA2FF))
                Text(name).font(.system(size: 12, weight: .bold, design: .rounded)).lineLimit(1)
            }
            HStack(spacing: 4) {
                if let b = info["branch"] as? String { chip("⑂ " + b) }
                if let n = info["dirty_count"] as? Int, n > 0 { chip("\(n) changed").fixedSize() }
                let ahead = info["ahead"] as? Int ?? 0, behind = info["behind"] as? Int ?? 0
                if ahead + behind > 0 { chip("↑\(ahead) ↓\(behind)").fixedSize() }
            }
            .help(info["last_commit"] as? String ?? "")
            Text(info["last_commit"] as? String ?? "").font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
            // Two to a row; with an odd number the first gets a row to itself.
            ForEach(Array(stride(from: -(jobs.count % 2), to: jobs.count, by: 2)), id: \.self) { i in
                HStack(spacing: 4) {
                    ForEach(jobs[max(0, i)..<min(i + 2, jobs.count)]) { button($0) }
                }
            }
            Spacer(minLength: 0)
            status(name)
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(Card())
    }

    private func chip(_ text: String) -> some View {
        Text(text).font(.system(size: 9, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Capsule().fill(.white.opacity(0.12)))
    }

    @ViewBuilder
    private func button(_ b: HubDev.JobButton) -> some View {
        let armed = b.job == "clean" && hub.armed
        let running = !b.job.hasSuffix("_stop") && (hub.state(b.job) == "running" || hub.pending == b.job)
        let symbol = b.job.hasSuffix("_stop") ? "stop.fill" : b.job.hasSuffix("start") ? "play.fill"
            : b.job.hasSuffix("install") ? "arrow.down.circle.fill" : b.job.hasSuffix("build") ? "hammer.fill" : "sparkles"
        let label = Label(armed ? "Tap again" : b.label, systemImage: symbol)
            .font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 23)
            .modifier(Tile(on: armed || running, tint: armed ? .orange : .blue))
        Group {
            if b.job == "android_install" && hub.androidDevices.count > 1 {
                Menu { ForEach(hub.androidDevices, id: \.serial) { d in Button(d.name) { hub.press(b.job, device: d.serial) } } } label: { label }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            } else {
                Button { hub.press(b.job) } label: { label }.buttonStyle(.plain)
            }
        }
        .disabled(!hub.enabled(b.job))
        .opacity(hub.enabled(b.job) || running ? 1 : 0.4)
    }

    /// Running, failed (until dismissed), or a success from the last minute.
    @ViewBuilder
    private func status(_ project: String) -> some View {
        let mine = hub.jobs.filter { $0.value["project"] as? String == project }
        if let (job, j) = mine.first(where: { $0.value["state"] as? String == "running" }) {
            HStack(spacing: 4) {
                Circle().fill(.blue).frame(width: 6, height: 6)
                Text("\(j["label"] as? String ?? job) ·").lineLimit(1)
                if let s = j["started"] as? Double { Text(Date(timeIntervalSince1970: s), style: .timer).monospacedDigit() }
                Spacer(minLength: 0)
                link("Log") { hub.openLog(job) }
                if HubDev.isBuild(job) == false { link("Stop") { hub.press(job.replacingOccurrences(of: "_start", with: "_stop")) } }
            }
            .font(.system(size: 10))
        } else if let (job, j) = mine.first(where: { $0.value["state"] as? String == "failed" && !hub.dismissed.contains("\($0.key)\($0.value["finished"] as? Int ?? 0)") }) {
            HStack(spacing: 4) {
                Circle().fill(.red).frame(width: 6, height: 6)
                Text("\(j["label"] as? String ?? job) failed").lineLimit(1).help(j["note"] as? String ?? "")
                Spacer(minLength: 0)
                link("Log") { hub.openLog(job) }
                link("Dismiss") { hub.dismissed.insert("\(job)\(j["finished"] as? Int ?? 0)") }
            }
            .font(.system(size: 10))
        } else if let last = hub.attributes["last_finished"] as? [String: Any], last["project"] as? String == project,
                  last["state"] as? String == "succeeded", Date.now.timeIntervalSince1970 - (last["finished"] as? Double ?? 0) < 60 {
            Label("\(last["label"] as? String ?? "") succeeded", systemImage: "checkmark.circle.fill")
                .font(.system(size: 10)).foregroundStyle(.green).lineLimit(1)
        }
    }

    private func link(_ text: String, _ action: @escaping () -> Void) -> some View {
        Button(text, action: action).buttonStyle(.plain).foregroundStyle(.blue).fixedSize()
    }
}

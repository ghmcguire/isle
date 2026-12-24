import SwiftUI
import AppKit
import Observation

func shell(_ path: String, _ args: [String]) async -> String {
    await withCheckedContinuation { done in
        DispatchQueue.global(qos: .utility).async {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { done.resume(returning: ""); return }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            done.resume(returning: String(decoding: data, as: UTF8.self))
        }
    }
}

struct Job: Identifiable, Equatable {
    let id: String
    var title: String
    var detail: String
    var started = Date.now
    var ok: Bool?
    var ended: Date?
}

struct Server: Identifiable { var id: Int { port }; let port: Int; let name: String; let pid: Int32 }
struct Device: Identifiable { let id: String; let name: String; let android: Bool }

@MainActor @Observable
final class DevTools {
    var running: [Job] = []
    var history: [Job] = []
    var servers: [Server] = []
    var devices: [Device] = []
    var avds: [String] = []
    @ObservationIgnored private var exitWatch: [String: DispatchSourceProcess] = [:]
    @ObservationIgnored private var builds: BuildWatcher?

    private let sdk = NSHomeDirectory() + "/Library/Android/sdk"

    func start() {
        builds = BuildWatcher { [weak self] name, ok in self?.finished(Job(id: UUID().uuidString, title: name, detail: "Xcode build", ok: ok, ended: .now)) }
    }

    /// Events from the `isle` command line tool.
    func handle(_ i: [String: String]) {
        guard let id = i["id"], let state = i["state"] else {
            if let t = i["title"] { Services.shared.island.flash(Activity(icon: "bell.fill", title: t, detail: i["detail"] ?? "", tint: .orange, tab: .dev)) }
            return
        }
        if state == "running" {
            running.removeAll { $0.id == id }
            running.append(Job(id: id, title: i["title"] ?? "Task", detail: i["detail"] ?? ""))
            // If the wrapper dies without reporting, the kernel tells us.
            if let pid = i["pid"].flatMap(Int32.init), pid > 0 {
                let s = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
                // Give the wrapper's own "done" event a moment to arrive first.
                s.setEventHandler { [weak self] in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        MainActor.assumeIsolated { self?.abandoned(id) }
                    }
                }
                s.resume()
                exitWatch[id] = s
            }
        } else if var job = running.first(where: { $0.id == id }) {
            job.ok = state == "done"
            job.ended = .now
            finished(job)
        }
    }

    private func abandoned(_ id: String) {
        guard var job = running.first(where: { $0.id == id }) else { return }
        job.ok = false
        job.ended = .now
        finished(job)
    }

    private func finished(_ job: Job) {
        exitWatch.removeValue(forKey: job.id)?.cancel()
        running.removeAll { $0.id == job.id }
        history.insert(job, at: 0)
        history = Array(history.prefix(10))
        let ok = job.ok ?? true
        let secs = job.detail == "Xcode build" ? "" : " · \(Int(job.ended!.timeIntervalSince(job.started)))s"
        Services.shared.island.flash(Activity(icon: ok ? "checkmark.circle.fill" : "xmark.octagon.fill", title: job.title,
                                              detail: (ok ? "Succeeded" : "Failed") + secs, tint: ok ? .green : .red, tab: .dev), seconds: 4.5)
    }

    /// Only runs while the Dev tab is on screen.
    func refresh() async {
        let lsof = await shell("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
        var pid: Int32 = 0, cmd = "", found: [Int: Server] = [:]
        let interesting = ["node", "python", "ruby", "java", "deno", "bun", "go", "php", "uvicorn", "vite", "nginx", "postgres", "redis", "ollama", "com.docke", "workerd", "http"]
        for line in lsof.split(separator: "\n") {
            let v = String(line.dropFirst())
            switch line.first {
            case "p": pid = Int32(v) ?? 0
            case "c": cmd = v
            case "n":
                if let port = v.split(separator: ":").last.flatMap({ Int($0) }), interesting.contains(where: { cmd.lowercased().hasPrefix($0) }) {
                    found[port] = Server(port: port, name: cmd, pid: pid)
                }
            default: break
            }
        }
        servers = found.values.sorted { $0.port < $1.port }

        var list: [Device] = []
        for line in await shell(sdk + "/platform-tools/adb", ["devices", "-l"]).split(separator: "\n").dropFirst() {
            let f = line.split(separator: " ")
            guard f.count > 1, f[1] == "device" else { continue }
            let model = f.first { $0.hasPrefix("model:") }.map { String($0.dropFirst(6)) } ?? String(f[0])
            list.append(Device(id: String(f[0]), name: model, android: true))
        }
        let sims = await shell("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"])
        if let obj = try? JSONSerialization.jsonObject(with: Data(sims.utf8)) as? [String: Any], let groups = obj["devices"] as? [String: [[String: Any]]] {
            for d in groups.values.flatMap({ $0 }) {
                if let u = d["udid"] as? String, let n = d["name"] as? String { list.append(Device(id: u, name: n, android: false)) }
            }
        }
        devices = list
        avds = ((try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.android/avd")) ?? [])
            .filter { $0.hasSuffix(".ini") }.map { String($0.dropLast(4)) }.sorted()
    }

    func boot(_ avd: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: sdk + "/emulator/emulator")
        p.arguments = ["-avd", avd]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        Services.shared.island.flash(Activity(icon: "iphone", title: avd, detail: "Booting emulator", tint: .green, tab: .dev))
    }

    func stop(_ d: Device) {
        Task {
            if d.android { _ = await shell(sdk + "/platform-tools/adb", ["-s", d.id, "emu", "kill"]) }
            else { _ = await shell("/usr/bin/xcrun", ["simctl", "shutdown", d.id]) }
            await refresh()
        }
    }
}

/// Watches Xcode's build log manifests with FSEvents and reports each finished build.
final class BuildWatcher {
    private var stream: FSEventStreamRef?
    private let report: @MainActor (String, Bool) -> Void
    private var seen: Set<String> = []
    private let since = Date.timeIntervalSinceReferenceDate

    init?(report: @escaping @MainActor (String, Bool) -> Void) {
        self.report = report
        let root = NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData"
        guard FileManager.default.fileExists(atPath: root) else { return nil }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            let me = Unmanaged<BuildWatcher>.fromOpaque(info!).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            for p in Set(list) where p.hasSuffix("/Logs/Build/LogStoreManifest.plist") { me.read(p) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        stream = FSEventStreamCreate(nil, callback, &ctx, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0, flags)
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    private func read(_ path: String) {
        guard let d = NSDictionary(contentsOfFile: path), let logs = d["logs"] as? [String: [String: Any]] else { return }
        for (id, log) in logs where !seen.contains(id) {
            guard let stop = log["timeStoppedRecording"] as? Double, stop > since else { continue }
            seen.insert(id)
            let name = log["schemeIdentifier-schemeName"] as? String ?? "Xcode"
            let status = (log["primaryObservable"] as? [String: Any])?["highLevelStatus"] as? String
            MainActor.assumeIsolated { report(name, status != "E") }
        }
    }
}

struct DevTab: View {
    private var dev: DevTools { Services.shared.dev }
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            column("TASKS & AGENTS") {
                ForEach(Services.shared.agents.sessions) { a in
                    row(a.state == "done" ? "checkmark.circle.fill" : a.state == "waiting" ? "hand.raised.fill" : "sparkles",
                        a.state == "done" ? .green : a.state == "waiting" ? .orange : .purple, "\(a.name) · \(a.project)") {
                        button("arrow.up.forward") { Services.shared.agents.open(a) }
                    }
                }
                ForEach(dev.running) { j in
                    row("circle.dotted", .orange, j.title) { Text(j.started, style: .timer).monospacedDigit() }
                }
                ForEach(dev.history) { j in
                    row(j.ok == true ? "checkmark.circle.fill" : "xmark.circle.fill", j.ok == true ? .green : .red, j.title) { Text(j.ended ?? .now, style: .time) }
                }
                if dev.running.isEmpty && dev.history.isEmpty && Services.shared.agents.sessions.isEmpty { empty("Use  isle run <cmd>") }
            }
            column("DEVICES") {
                ForEach(dev.devices) { d in
                    row(d.android ? "candybarphone" : "iphone", .green, d.name) { button("stop.fill") { dev.stop(d) } }
                }
                if dev.devices.isEmpty { empty("None running") }
                if !dev.avds.isEmpty {
                    Menu("Start emulator") { ForEach(dev.avds, id: \.self) { a in Button(a) { dev.boot(a) } } }.controlSize(.small)
                }
            }
            column("SERVERS") {
                ForEach(dev.servers) { s in
                    row("circle.fill", .green, ":\(s.port)  \(s.name)") {
                        button("safari") { NSWorkspace.shared.open(URL(string: "http://localhost:\(s.port)")!) }
                    }
                    .contextMenu { Button("Stop \(s.name) (pid \(s.pid))") { kill(s.pid, SIGTERM) } }
                }
                if dev.servers.isEmpty { empty("Nothing listening") }
            }
        }
        .task {
            while !Task.isCancelled {
                await dev.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func column<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            ScrollView { VStack(alignment: .leading, spacing: 5, content: content) }.scrollIndicators(.never)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func row<T: View>(_ icon: String, _ tint: Color, _ title: String, @ViewBuilder _ trailing: () -> T) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 9)).foregroundStyle(tint)
            Text(title).font(.system(size: 11)).lineLimit(1)
            Spacer(minLength: 2)
            trailing().font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
    private func button(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
    private func empty(_ t: String) -> some View { Text(t).font(.system(size: 11)).foregroundStyle(.secondary) }
}

import SwiftUI
import AppKit
import Observation
import SQLite3

struct Message: Identifiable { let id: Int64; let sender: String; let body: String; let date: Date; let source: String }

/// Reads Discord banners from macOS's notification store (needs Full Disk Access).
/// This avoids automating a user account, which Discord's terms forbid.
@MainActor @Observable
final class Discord {
    var messages: [Message] = []
    var needsAccess = false
    var enabled: Bool = UserDefaults.standard.object(forKey: "discord.enabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "discord.enabled"); start() }
    }
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var lastID: Int64 = 0
    @ObservationIgnored private var pending: Task<Void, Never>?
    private let path = NSHomeDirectory() + "/Library/Group Containers/group.com.apple.usernoted/db2/db"

    func start() {
        source?.cancel()
        source = nil
        guard enabled else { messages = []; needsAccess = false; return }
        let fd = Darwin.open(path + "-wal", O_EVTONLY)
        needsAccess = fd < 0
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
        read(announce: false)
    }

    private func changed() {
        if let s = source, !s.data.intersection([.delete, .rename]).isEmpty { start(); return }
        guard pending == nil else { return }  // coalesce bursts
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.pending = nil
            self?.read(announce: true)
        }
    }

    private func read(announce: Bool) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { needsAccess = true; return }
        let sql = """
        SELECT r.rec_id, a.identifier, r.data FROM record r JOIN app a ON a.app_id = r.app_id
        WHERE r.rec_id > \(lastID) AND (a.identifier LIKE '%discord%' OR a.identifier LIKE '%chrome%' OR a.identifier LIKE '%safari%'
          OR a.identifier LIKE '%arc%' OR a.identifier LIKE '%firefox%' OR a.identifier LIKE '%yab%')
        ORDER BY r.rec_id
        """
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { needsAccess = true; return }
        defer { sqlite3_finalize(st) }
        needsAccess = false
        while sqlite3_step(st) == SQLITE_ROW {
            let id = sqlite3_column_int64(st, 0)
            lastID = max(lastID, id)
            let app = String(cString: sqlite3_column_text(st, 1))
            guard let bytes = sqlite3_column_blob(st, 2) else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(st, 2)))
            guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let req = plist["req"] as? [String: Any] else { continue }
            let title = req["titl"] as? String ?? ""
            let sub = req["subt"] as? String ?? ""
            let body = req["body"] as? String ?? ""
            // Browser notifications only count when they come from discord.com.
            if !app.lowercased().contains("discord") && !"\(sub) \(req["iden"] as? String ?? "")".contains("discord.com") { continue }
            let when = (plist["date"] as? Double).map(Date.init(timeIntervalSinceReferenceDate:)) ?? .now
            messages.insert(Message(id: id, sender: title, body: body, date: when, source: app), at: 0)
            if announce { Services.shared.island.flash(Activity(icon: "bubble.left.fill", title: title, detail: body, tint: .indigo, tab: .discord), seconds: 5) }
        }
        messages = Array(messages.prefix(20))
    }

    func open(_ m: Message?) {
        let id = m?.source ?? "com.hnc.Discord"
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id), m != nil || id.contains("Discord") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } else {
            NSWorkspace.shared.open(URL(string: "https://discord.com/channels/@me")!)
        }
    }
}

struct DiscordTab: View {
    private var d: Discord { Services.shared.discord }
    var body: some View {
        if !d.enabled {
            Hint(icon: "bubble.left.and.bubble.right", text: "Discord is turned off in Settings")
        } else if d.needsAccess {
            Hint(icon: "lock.shield", text: "To show Discord messages, give Isle Full Disk Access, then relaunch it", button: "Open Privacy Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }
        } else if d.messages.isEmpty {
            Hint(icon: "bubble.left.and.bubble.right", text: "No recent Discord notifications", button: "Open Discord") { d.open(nil) }
        } else {
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(d.messages) { m in
                        Button { d.open(m) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(m.sender).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                    Spacer()
                                    Text(m.date, style: .time).font(.system(size: 9)).foregroundStyle(.secondary)
                                }
                                Text(m.body).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(Card(radius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}

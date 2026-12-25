import SwiftUI
import AppKit
import Observation

struct Countdown: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var end: Date
    var total: Double?
}

/// Drains as the time runs out.
struct Ring<S: Shape>: View {
    var shape: S
    var end: Date
    var total: Double
    var color: Color
    var body: some View {
        TimelineView(.periodic(from: end.addingTimeInterval(-8 * 86400), by: 1)) { context in
            shape.trim(from: 0, to: max(0, min(1, end.timeIntervalSince(context.date) / max(1, total))))
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }
}

/// Timers kept in Isle, plus Home Assistant's `timer.*` helpers. Nothing ticks here: each timer is one
/// kernel timer for its end, and the visible digits are drawn by SwiftUI only while on screen.
@MainActor @Observable
final class Timers {
    struct HATimer: Identifiable {
        let id: String
        var name: String
        var state: String
        var end: Date?
        var remaining: String
        var duration: String
    }
    var local: [Countdown] = []
    var home: [String: HATimer] = [:]
    @ObservationIgnored private var fires: [String: DispatchSourceTimer] = [:]

    /// Everything counting down right now, soonest first.
    var active: [Countdown] {
        (local + home.values.compactMap { t in t.state == "active" ? t.end.map { Countdown(id: t.id, name: t.name, end: $0, total: Self.clock(t.duration)) } : nil })
            .sorted { $0.end < $1.end }
    }

    func load() {
        let saved = UserDefaults.standard.data(forKey: "timers").flatMap { try? JSONDecoder().decode([Countdown].self, from: $0) } ?? []
        for t in saved {
            if t.end > .now { local.append(t); schedule(t) }
            else if t.end > .now - 3600 { ring(t.name) }  // ran out while we weren't running
        }
        save()
    }

    func add(seconds: Double, name: String = "") {
        guard seconds >= 1, seconds <= 7 * 86400 else { return }
        let t = Countdown(id: UUID().uuidString, name: name.isEmpty ? "\(Self.short(seconds)) timer" : name, end: .now + seconds, total: seconds)
        local.append(t)
        schedule(t)
        save()
        Services.shared.island.flash(Activity(icon: "timer", title: t.name, detail: "Started", tint: .white, tab: .calendar), seconds: 1.8)
    }

    func cancel(_ id: String) {
        if id.hasPrefix("timer.") { Services.shared.home.call("timer", "cancel", id); return }
        fires.removeValue(forKey: id)?.cancel()
        local.removeAll { $0.id == id }
        save()
    }

    func update(_ id: String, state: String, attributes a: [String: Any]) {
        let old = home[id]
        let end = (a["finishes_at"] as? String).flatMap(Agenda.parse)
        let t = HATimer(id: id, name: a["friendly_name"] as? String ?? id, state: state, end: state == "active" ? end : nil,
                        remaining: a["remaining"] as? String ?? "", duration: a["duration"] as? String ?? "")
        home[id] = t
        // Active to idle right at its end means it ran out; earlier means it was cancelled.
        if state == "idle", let e = old?.end, abs(e.timeIntervalSinceNow) < 5 { ring(t.name) }
    }

    func clearHome() { home = [:] }

    private func schedule(_ t: Countdown) {
        let s = DispatchSource.makeTimerSource(queue: .main)
        s.schedule(wallDeadline: .now() + max(0, t.end.timeIntervalSinceNow), leeway: .milliseconds(200))
        s.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.cancel(t.id)
                self?.ring(t.name)
            }
        }
        s.resume()
        fires[t.id] = s
    }

    private func ring(_ name: String) {
        NSSound(named: "Glass")?.play()
        Services.shared.island.flash(Activity(icon: "timer", title: name, detail: "Time's up", tint: .yellow, tab: .calendar), seconds: 10)
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(local), forKey: "timers") }

    /// Home Assistant writes durations as h:mm:ss.
    static func clock(_ text: String) -> Double? {
        let parts = text.split(separator: ":").compactMap { Double($0) }
        return parts.isEmpty ? nil : parts.reduce(0) { $0 * 60 + $1 }
    }

    static func short(_ s: Double) -> String {
        let s = Int(s)
        return s % 3600 == 0 ? "\(s / 3600) hr" : s % 60 == 0 ? "\(s / 60) min" : "\(s) sec"
    }

    /// "90s", "5m", "1h30m" or a bare number of minutes.
    static func seconds(_ text: String) -> Double? {
        if let m = Double(text) { return m * 60 }
        var total = 0.0, digits = ""
        for c in text.lowercased() {
            if c.isNumber || c == "." { digits.append(c); continue }
            guard let n = Double(digits), let unit = ["h": 3600.0, "m": 60, "s": 1][String(c)] else { return nil }
            total += n * unit
            digits = ""
        }
        return digits.isEmpty && total > 0 ? total : nil
    }
}

struct CountdownText: View {
    var end: Date
    var body: some View {
        // One redraw a second. Text(timerInterval:) costs far more CPU in this window.
        TimelineView(.periodic(from: end.addingTimeInterval(-8 * 86400), by: 1)) { context in
            Text(timestamp(end.timeIntervalSince(context.date).rounded(.up))).monospacedDigit()
        }
    }
}

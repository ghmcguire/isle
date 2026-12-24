import SwiftUI
import AppKit
import Observation

/// Home Assistant's calendars. Events are fetched when a calendar entity changes or the tab opens,
/// and one timer is set for the next moment anything on screen needs to change.
@MainActor @Observable
final class Agenda {
    struct Event: Identifiable, Equatable {
        var id: String { "\(calendar)|\(start.timeIntervalSince1970)|\(title)" }
        var calendar: String
        var title: String
        var start: Date
        var end: Date
        var allDay: Bool
        var location: String
        var link: URL?
    }
    var events: [Event] = []
    var names: [String: String] = [:]
    var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "calendar.hidden") ?? ["calendar.radarr", "calendar.sonarr"])
    /// A timed event starting within ten minutes (or just started).
    var soon: Event?
    @ObservationIgnored private var fire: DispatchSourceTimer?
    @ObservationIgnored private var announced: Set<String> = []

    var visible: [String] { names.keys.filter { !hidden.contains($0) }.sorted() }
    var upcoming: [Event] { events.filter { $0.end > .now && !hidden.contains($0.calendar) } }

    static func parse(_ s: String) -> Date? {
        if s.count == 10 {  // all-day: a local date
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            return f.date(from: s)
        }
        return ISO8601DateFormatter().date(from: s.replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression))
    }

    func entity(_ id: String, name: String) {
        names[id] = name
    }

    func refresh() {
        guard !visible.isEmpty else { return }
        let start = Calendar.current.startOfDay(for: .now)
        let f = ISO8601DateFormatter()
        Services.shared.home.fetchEvents(visible, from: f.string(from: start), to: f.string(from: start + 7 * 86400))
    }

    func receive(_ response: [String: Any]) {
        var list: [Event] = []
        for (calendar, v) in response {
            for e in (v as? [String: Any])?["events"] as? [[String: Any]] ?? [] {
                guard let s = e["start"] as? String, let start = Self.parse(s), let end = (e["end"] as? String).flatMap(Self.parse) else { continue }
                let location = e["location"] as? String ?? ""
                list.append(Event(calendar: calendar, title: e["summary"] as? String ?? "Event", start: start, end: end, allDay: s.count == 10,
                                  location: location, link: Self.meetingLink(location + " " + (e["description"] as? String ?? ""))))
            }
        }
        events = list.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        tick()
    }

    private static func meetingLink(_ text: String) -> URL? {
        let pattern = "https://([a-z0-9-]+\\.)?(meet\\.google\\.com|zoom\\.us|teams\\.microsoft\\.com|teams\\.live\\.com|webex\\.com)/[^\\s<>\"']+"
        return text.range(of: pattern, options: .regularExpression).flatMap { URL(string: String(text[$0])) }
    }

    /// Announce what's due, then sleep until the next boundary.
    private func tick() {
        let now = Date.now
        let timed = upcoming.filter { !$0.allDay }
        soon = timed.first { $0.start.timeIntervalSince(now) <= 600 && now.timeIntervalSince($0.start) < 300 }
        if let e = soon {
            let started = now >= e.start
            if announced.insert(e.id + (started ? "now" : "soon")).inserted {
                Services.shared.island.flash(Activity(icon: "calendar", title: e.title,
                    detail: started ? "Starting now" : "In \(max(1, Int((e.start.timeIntervalSince(now) / 60).rounded(.up)))) min", tint: .red, tab: .calendar), seconds: 7)
            }
        }
        let midnight = Calendar.current.startOfDay(for: now) + 86400 + 5
        let next = (timed.flatMap { [$0.start - 600, $0.start, $0.start + 300, $0.end] } + [midnight]).filter { $0 > now }.min() ?? midnight
        fire?.cancel()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(wallDeadline: .now() + next.timeIntervalSince(now) + 0.5, leeway: .seconds(1))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                if next == midnight { self?.refresh() }
                self?.tick()
            }
        }
        t.resume()
        fire = t
    }

    func setHidden(_ id: String, _ hide: Bool) {
        if hide { hidden.insert(id) } else { hidden.remove(id) }
        UserDefaults.standard.set(hidden.sorted(), forKey: "calendar.hidden")
        refresh()
        tick()
    }
}

struct CalendarTab: View {
    private var agenda: Agenda { Services.shared.agenda }
    private var timers: Timers { Services.shared.timers }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            timerColumn.frame(width: 250)
            eventColumn
        }
        .onAppear { agenda.refresh() }
    }

    private var timerColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("TIMERS")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                ForEach([1, 3, 5, 10, 15, 25, 30, 60], id: \.self) { m in
                    Button { timers.add(seconds: Double(m * 60)) } label: {
                        Text("\(m)m").font(.system(size: 11, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 24).modifier(Tile())
                    }
                    .buttonStyle(.plain)
                }
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(timers.active) { t in
                        row(t.name) {
                            CountdownText(end: t.end).font(.system(size: 13, weight: .bold, design: .rounded))
                            icon("xmark.circle.fill") { timers.cancel(t.id) }
                        }
                    }
                    ForEach(timers.home.values.filter { $0.state != "active" }.sorted { $0.name < $1.name }) { t in
                        row(t.name) {
                            Text(t.state == "paused" ? t.remaining : t.duration).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                            icon("play.circle.fill") { Services.shared.home.call("timer", "start", t.id) }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private var eventColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                heading("NEXT 7 DAYS")
                Spacer()
                Menu {
                    ForEach(agenda.names.keys.sorted(), id: \.self) { id in
                        Toggle(agenda.names[id] ?? id, isOn: Binding(get: { !agenda.hidden.contains(id) }, set: { agenda.setHidden(id, !$0) }))
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 11)) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            if agenda.upcoming.isEmpty {
                Hint(icon: "calendar", text: Services.shared.home.connected ? "Nothing coming up" : Services.shared.home.status)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(agenda.upcoming.prefix(20)) { e in
                            row(e.title, detail: "\(when(e)) · \(agenda.names[e.calendar] ?? "")") {
                                if let l = e.link {
                                    Button("Join") { NSWorkspace.shared.open(l) }.controlSize(.mini)
                                }
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    private func when(_ e: Agenda.Event) -> String {
        let c = Calendar.current
        let day = c.isDateInToday(e.start) || e.start < .now ? "Today" : c.isDateInTomorrow(e.start) ? "Tomorrow" : e.start.formatted(.dateTime.weekday(.wide))
        return e.allDay ? "\(day), all day" : "\(day) \(e.start.formatted(date: .omitted, time: .shortened))"
    }

    private func heading(_ t: String) -> some View { Text(t).font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary) }

    private func icon(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 14)).foregroundStyle(.secondary) }.buttonStyle(.plain)
    }

    private func row<T: View>(_ title: String, detail: String = "", @ViewBuilder trailing: () -> T) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.07)))
    }
}

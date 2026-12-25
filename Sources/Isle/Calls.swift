import SwiftUI
import AppKit
import Observation
import CoreAudio

private func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

private func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
    var a = address(selector, scope)
    var size = UInt32(MemoryLayout<T>.size)
    return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) == noErr }
}

private struct Shortcut { var key: CGKeyCode; var flags: CGEventFlags }

private struct CallApp {
    var prefix: String          // bundle id prefix of the process holding the mic
    var name: String
    var app: String             // bundle id of the app to control
    var camera: Shortcut?
    var leave: Shortcut?
    var browser = false
    var phone = false           // FaceTime and iPhone calls relayed to this Mac
}

private let cmd = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift
private let callApps: [CallApp] = [
    CallApp(prefix: "us.zoom", name: "Zoom", app: "us.zoom.xos", camera: Shortcut(key: 9, flags: [cmd, shift]), leave: Shortcut(key: 13, flags: cmd)),
    CallApp(prefix: "com.microsoft.teams", name: "Teams", app: "com.microsoft.teams2", camera: Shortcut(key: 31, flags: [cmd, shift]), leave: Shortcut(key: 4, flags: [cmd, shift])),
    CallApp(prefix: "com.apple.TelephonyUtilities", name: "Phone / FaceTime", app: "com.apple.FaceTime", camera: nil, leave: nil, phone: true),
    CallApp(prefix: "com.apple.avconferenced", name: "Phone / FaceTime", app: "com.apple.FaceTime", camera: nil, leave: nil, phone: true),
    CallApp(prefix: "com.apple.FaceTime", name: "Phone / FaceTime", app: "com.apple.FaceTime", camera: nil, leave: nil, phone: true),
    CallApp(prefix: "com.tinyspeck.slackmacgap", name: "Slack", app: "com.tinyspeck.slackmacgap", camera: nil, leave: Shortcut(key: 4, flags: [cmd, shift])),
    CallApp(prefix: "com.hnc.Discord", name: "Discord", app: "com.hnc.Discord", camera: nil, leave: nil),
    CallApp(prefix: "Cisco-Systems.Spark", name: "Webex", app: "Cisco-Systems.Spark", camera: nil, leave: nil),
    CallApp(prefix: "com.google.Chrome", name: "Chrome", app: "com.google.Chrome", browser: true),
    CallApp(prefix: "com.apple.WebKit", name: "Safari", app: "com.apple.Safari", browser: true),
    CallApp(prefix: "com.apple.Safari", name: "Safari", app: "com.apple.Safari", browser: true),
    CallApp(prefix: "company.thebrowser", name: "Arc", app: "company.thebrowser.Browser", browser: true),
    CallApp(prefix: "com.brave", name: "Brave", app: "com.brave.Browser", browser: true),
    CallApp(prefix: "com.microsoft.edgemac", name: "Edge", app: "com.microsoft.edgemac", browser: true),
    CallApp(prefix: "org.mozilla", name: "Firefox", app: "org.mozilla.firefox", browser: true),
    CallApp(prefix: "dev.serafim.fast", name: "Yab", app: "dev.serafim.fast", browser: true),
]

private let meetingSites = [("meet.google.com/", "Google Meet"), ("zoom.us/wc", "Zoom"), ("zoom.us/j/", "Zoom"), ("teams.microsoft.com", "Teams"),
                            ("teams.live.com", "Teams"), ("discord.com/channels", "Discord"), ("app.slack.com", "Slack huddle"),
                            ("whereby.com/", "Whereby"), ("facetime.apple.com", "FaceTime")]

/// A call = a known call app or browser holding the microphone. CoreAudio pushes changes to us.
@MainActor @Observable
final class Calls {
    struct Call: Equatable {
        var name: String
        var bundle: String
        var browser: Bool
        var site: String?
        var phone = false
        var ringing = false
        var started = Date.now
    }
    var call: Call?
    var muted = false
    var note = ""

    @ObservationIgnored private var device = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var app: CallApp?
    @ObservationIgnored private var savedVolume: Float32?
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// The system's call daemons. A ringtone is output only, so their audio state is watched directly.
    @ObservationIgnored private var watched: Set<AudioObjectID> = []
    @ObservationIgnored private var endedAt = Date.distantPast
    @ObservationIgnored private lazy var listener: AudioObjectPropertyListenerBlock = { _, _ in
        MainActor.assumeIsolated { Services.shared.calls.changed() }
    }

    func start() {
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, listener)
        var list = address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &list, .main, listener)
        changed()
    }

    private func changed() {
        var current = AudioObjectID(kAudioObjectUnknown)
        _ = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, &current)
        if current != device {
            var a = address(kAudioDevicePropertyDeviceIsRunningSomewhere)
            if device != kAudioObjectUnknown { AudioObjectRemovePropertyListenerBlock(device, &a, .main, listener) }
            if muted { setMute(false) }
            device = current
            AudioObjectAddPropertyListenerBlock(device, &a, .main, listener)
        }
        watchCallDaemons()
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))  // apps open and close the mic in bursts
            if !Task.isCancelled { self?.evaluate() }
        }
    }

    /// Every process using Core Audio (macOS 14.2+).
    private func processes() -> [(id: AudioObjectID, bundle: String)] {
        guard #available(macOS 14.2, *) else { return [] }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var a = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var bundle: CFString = "" as CFString
            return read(id, kAudioProcessPropertyBundleID, &bundle) ? (id, bundle as String) : nil
        }
    }

    private func isRunning(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var running: UInt32 = 0
        return read(id, selector, &running) && running != 0
    }

    private func watchCallDaemons() {
        guard #available(macOS 14.2, *) else { return }
        let daemons = Set(processes().filter { p in callApps.contains { $0.phone && p.bundle.hasPrefix($0.prefix) } }.map(\.id))
        for id in daemons.subtracting(watched) {
            for selector in [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput] {
                var a = address(selector)
                AudioObjectAddPropertyListenerBlock(id, &a, .main, listener)
            }
        }
        watched = daemons  // listeners on a process that exited go away with it
    }

    private func evaluate() {
        guard #available(macOS 14.2, *) else { return }
        let all = processes()
        func match(_ selector: AudioObjectPropertySelector, phoneOnly: Bool) -> CallApp? {
            all.lazy.compactMap { p in callApps.first { p.bundle.hasPrefix($0.prefix) && (!phoneOnly || $0.phone) && self.isRunning(p.id, selector) } }.first
        }
        var found = match(kAudioProcessPropertyIsRunningInput, phoneOnly: false)
        var ringing = false
        // Ringtone or dial tone: sound from the call service with no mic yet. A hang-up beep right
        // after a call isn't one.
        if found == nil, call?.ringing != false, Date.now.timeIntervalSince(endedAt) > 5,
           let caller = match(kAudioProcessPropertyIsRunningOutput, phoneOnly: true) {
            found = caller
            ringing = true
        }
        guard let found else { end(); return }
        guard call?.bundle != found.app || call?.ringing != ringing else { return }
        app = found
        note = ""
        var c = Call(name: found.name, bundle: found.app, browser: found.browser)
        c.phone = found.phone
        c.ringing = ringing
        if found.browser { c.site = meetingTab(activate: false) }
        call = c
        Services.shared.island.flash(Activity(icon: found.phone ? "phone.fill" : "video.fill",
                                              title: ringing ? "Incoming or outgoing call" : c.site ?? "\(c.name) call",
                                              detail: ringing ? "Ringing" : "Hover for mute and leave", tint: .green, tab: .call), seconds: ringing ? 6 : 3)
    }

    private func end() {
        guard call != nil else { return }
        endedAt = .now
        if muted { setMute(false) }  // never leave the mic muted behind
        call = nil
        app = nil
        if Services.shared.island.tab == .call { Services.shared.island.tab = .home }
    }

    // MARK: Mute (system-wide, so it works in every app and browser)

    func setMute(_ on: Bool) {
        var a = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput)
        var settable = DarwinBoolean(false)
        if AudioObjectHasProperty(device, &a), AudioObjectIsPropertySettable(device, &a, &settable) == noErr, settable.boolValue {
            var v: UInt32 = on ? 1 : 0
            guard AudioObjectSetPropertyData(device, &a, 0, nil, 4, &v) == noErr else { note = "This mic can't be muted"; return }
        } else {
            // Mics without a mute switch: drop the input gain instead.
            var va = address(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeInput)
            var level: Float32 = 0
            if on { guard read(device, kAudioDevicePropertyVolumeScalar, &level, kAudioDevicePropertyScopeInput) else { note = "This mic can't be muted"; return }; savedVolume = level; level = 0 }
            else { level = savedVolume ?? 0.75 }
            guard AudioObjectSetPropertyData(device, &va, 0, nil, 4, &level) == noErr else { note = "This mic can't be muted"; return }
        }
        muted = on
    }

    // MARK: Camera and leave

    var canCamera: Bool { app?.camera != nil || call?.site == "Google Meet" }
    var canLeave: Bool { app?.leave != nil || (app?.browser == true && call?.site != nil) }

    func camera() {
        if app?.browser == true {
            guard meetingTab(activate: true) != nil else { return }
            press(Shortcut(key: 14, flags: cmd), bundle: app!.app, restore: true)  // Meet: ⌘E
        } else if let s = app?.camera {
            press(s, bundle: app!.app, restore: true)
        }
    }

    func leave() {
        guard let app else { return }
        if app.browser { closeMeetingTab() }
        else if let s = app.leave { press(s, bundle: app.app, restore: false) }
    }

    func show() {
        guard let app else { return }
        if app.browser && meetingTab(activate: true) != nil { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: app.app).first?.activate()
    }

    private func press(_ s: Shortcut, bundle: String, restore: Bool) {
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
            note = "Allow Isle under Accessibility, then try again"
            return
        }
        guard let target = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return }
        let previous = NSWorkspace.shared.frontmostApplication
        target.activate()
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle else { note = "Couldn't bring \(target.localizedName ?? "the app") forward"; return }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: s.key, keyDown: down)
                e?.flags = s.flags
                e?.postToPid(target.processIdentifier)
            }
            try? await Task.sleep(for: .milliseconds(200))
            if restore { previous?.activate() }
        }
    }

    // MARK: Browser tabs (Chromium browsers and Safari are scriptable)

    private var scriptable: Bool { ["Chrome", "Safari", "Arc", "Brave", "Edge"].contains(app?.name ?? "") }

    private func run(_ source: String) -> String? {
        var error: NSDictionary?
        let r = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if (error?[NSAppleScript.errorNumber] as? Int) == -1743 { note = "Allow Isle under Automation to control browser tabs" }
        return error == nil ? r?.stringValue : nil
    }

    /// Finds the meeting tab and optionally brings it forward. Returns the service name.
    private func meetingTab(activate: Bool) -> String? {
        guard let app, scriptable, !NSRunningApplication.runningApplications(withBundleIdentifier: app.app).isEmpty else { return nil }
        for (match, name) in meetingSites {
            let select = !activate ? "" : app.name == "Safari" ? "set current tab of w to t\nset index of w to 1\nactivate"
                : app.name == "Arc" ? "tell t to select\nactivate" : "set active tab index of w to i\nset index of w to 1\nactivate"
            let found = run("""
            tell application id "\(app.app)"
                repeat with w in windows
                    set i to 0
                    repeat with t in tabs of w
                        set i to i + 1
                        if URL of t contains "\(match)" then
                            \(select)
                            return "yes"
                        end if
                    end repeat
                end repeat
            end tell
            return "no"
            """)
            if found == "yes" { return name }
            if found == nil { return nil }
        }
        return nil
    }

    private func closeMeetingTab() {
        guard let app, scriptable, let match = meetingSites.first(where: { $0.1 == call?.site })?.0 else { return }
        _ = run("""
        tell application id "\(app.app)"
            repeat with w in windows
                repeat with t in tabs of w
                    if URL of t contains "\(match)" then
                        close t
                        return "yes"
                    end if
                end repeat
            end repeat
        end tell
        """)
    }
}

struct CallTab: View {
    private var calls: Calls { Services.shared.calls }
    var body: some View {
        if let c = calls.call {
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    Circle().fill(.green).frame(width: 7, height: 7).shadow(color: .green, radius: 5)
                    Text(c.ringing ? "Ringing · \(c.name)" : c.site.map { "\($0) · \(c.name)" } ?? "\(c.name) call").font(.system(size: 13, weight: .semibold))
                    if !c.ringing { Text(c.started, style: .timer).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary) }
                }
                HStack(spacing: 14) {
                    button(calls.muted ? "mic.slash.fill" : "mic.fill", calls.muted ? "Unmute" : "Mute", calls.muted ? .red : .white.opacity(0.14)) { calls.setMute(!calls.muted) }
                    if calls.canCamera { button("video.fill", "Camera", .white.opacity(0.14)) { calls.camera() } }
                    button("macwindow", "Show", .white.opacity(0.14)) { calls.show() }
                    if calls.canLeave { button("phone.down.fill", "Leave", .red) { calls.leave() } }
                }
                Text(calls.note.isEmpty ? (calls.muted ? "Mic muted for the whole Mac" : " ") : calls.note)
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Hint(icon: "video", text: "No active call")
        }
    }
    private func button(_ icon: String, _ label: String, _ fill: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(width: 48, height: 48)
                    .background(Circle().fill(fill.gradient)).overlay(Circle().strokeBorder(.white.opacity(0.14))).contentTransition(.symbolEffect(.replace))
                Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}

import AppKit

/// Native messaging host: the browser launches this binary for the extension and speaks
/// length-prefixed JSON over stdio. It only relays to and from the running app.
enum BrowserHost {
    static let state = Notification.Name("dev.gabemcg.isle.browser.state")
    static let command = Notification.Name("dev.gabemcg.isle.browser.command")

    static func run() -> Never {
        let center = DistributedNotificationCenter.default()
        // Each browser profile runs its own bridge, so messages carry which one they're from and for.
        let me = String(getpid())
        center.addObserver(forName: command, object: nil, queue: nil) { note in
            guard note.userInfo?["to"] == nil || note.userInfo?["to"] as? String == me,
                  let c = note.userInfo?["command"] as? String,
                  let body = try? JSONSerialization.data(withJSONObject: ["command": c]) else { return }
            var length = UInt32(body.count).littleEndian
            FileHandle.standardOutput.write(Data(bytes: &length, count: 4) + body)
        }
        let browser = NSRunningApplication(processIdentifier: getppid())?.bundleIdentifier ?? ""
        Thread.detachNewThread {
            let input = FileHandle.standardInput
            func read(_ n: Int) -> Data? {
                var data = Data()
                while data.count < n {
                    guard let chunk = try? input.read(upToCount: n - data.count), !chunk.isEmpty else { return nil }
                    data.append(chunk)
                }
                return data
            }
            while let head = read(4) {
                let length = head.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
                guard length > 0, length < 1 << 20, let body = read(length) else { break }
                center.postNotificationName(state, object: nil, userInfo: ["json": String(decoding: body, as: UTF8.self), "browser": browser, "host": me], deliverImmediately: true)
            }
            // Browser closed: tell the app its tab is gone.
            center.postNotificationName(state, object: nil, userInfo: ["host": me], deliverImmediately: true)
            exit(0)
        }
        RunLoop.main.run()
        exit(0)
    }
}

import AppKit

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "post" {
    // CLI mode: `Isle post key=value ...` forwards an event to the running app and exits.
    var info: [String: String] = [:]
    for a in args.dropFirst() {
        let kv = a.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if kv.count == 2 { info[String(kv[0])] = String(kv[1]) }
    }
    DistributedNotificationCenter.default().postNotificationName(.init("dev.gabemcg.isle.event"), object: nil, userInfo: info, deliverImmediately: true)
    exit(0)
}

if args.contains(where: { $0.hasPrefix("chrome-extension://") }) { BrowserHost.run() }

if args.first == "agent" {
    AgentHook.run(Array(args.dropFirst()))
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}

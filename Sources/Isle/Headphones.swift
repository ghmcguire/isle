import AppKit
import CoreAudio
import AudioToolbox

private func property(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

/// The Mac's output volume.
@MainActor
enum Volume {
    static func change(by step: Float) {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var output = property(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &output, 0, nil, &size, &device)
        var address = property(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        var level: Float32 = 0
        size = 4
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &level) == noErr else {
            Services.shared.island.show(Gauge(kind: .level, icon: "speaker.slash.fill", title: "Fixed", value: 0))
            return
        }
        level = max(0, min(1, level + step))
        AudioObjectSetPropertyData(device, &address, 0, nil, 4, &level)
        let icon = level == 0 ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        Services.shared.island.show(Gauge(kind: .level, icon: icon, title: "\(Int((level * 100).rounded()))%", value: Double(level)))
    }
}

/// Announces Bluetooth headphones and speakers as Core Audio gains them, so no Bluetooth scanning is needed.
@MainActor
final class Headphones {
    private var known: Set<String> = []

    func start() {
        known = Set(bluetoothOutputs())
        var address = property(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            MainActor.assumeIsolated { Services.shared.headphones.changed() }
        }
    }

    private func changed() {
        let now = Set(bluetoothOutputs())
        for name in now.subtracting(known) { announce(name) }
        known = now
    }

    private func bluetoothOutputs() -> [String] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = property(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var transport: UInt32 = 0, length: UInt32 = 4
            var kind = property(kAudioDevicePropertyTransportType)
            guard AudioObjectGetPropertyData(id, &kind, 0, nil, &length, &transport) == noErr,
                  [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport) else { return nil }
            var streams = property(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var streamBytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamBytes) == noErr, streamBytes > 0 else { return nil }
            var label = property(kAudioObjectPropertyName)
            var name: Unmanaged<CFString>?
            length = UInt32(MemoryLayout<CFString>.size)
            guard AudioObjectGetPropertyData(id, &label, 0, nil, &length, &name) == noErr else { return nil }
            return name?.takeRetainedValue() as String?
        }
    }

    private func announce(_ name: String) {
        let lower = name.lowercased()
        let icon = lower.contains("airpods max") ? "airpodsmax" : lower.contains("airpods pro") ? "airpodspro"
            : lower.contains("airpods") ? "airpods" : lower.contains("beats") ? "beats.headphones" : "headphones"
        Services.shared.island.flash(Activity(icon: icon, title: name, detail: "Connected"), seconds: 3)
        Task {
            try? await Task.sleep(for: .seconds(2))  // the battery report lags the connection
            guard let battery = await battery(name), known.contains(name) else { return }
            Services.shared.island.flash(Activity(icon: icon, title: name, detail: battery), seconds: 4)
        }
    }

    private func battery(_ name: String) async -> String? {
        let json = await shell("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let list = (root["SPBluetoothDataType"] as? [[String: Any]])?.first?["device_connected"] as? [[String: [String: Any]]],
              let info = list.compactMap({ $0[name] }).first else { return nil }
        let parts = [("", "Main"), ("L ", "Left"), ("R ", "Right"), ("Case ", "Case")].compactMap { label, key in
            (info["device_batteryLevel" + key] as? String).map { label + $0 }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

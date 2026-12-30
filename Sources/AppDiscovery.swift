import AppKit
import CoreAudio
import Darwin

struct MixerApp: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    /// Core Audio process object IDs, not Unix process IDs.
    let processIDs: [AudioObjectID]
    let isPlaying: Bool
}

@MainActor
final class AppDiscovery {
    private var icons: [String: NSImage] = [:]

    func outputDeviceID() -> AudioObjectID {
        HALCatalog.number(HALCatalog.system, kAudioHardwarePropertyDefaultOutputDevice)
    }

    func scan() -> [MixerApp] {
        let running = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.processIdentifier > 0 && $0.processIdentifier != getpid()
        }
        let regular = running.filter { $0.activationPolicy == .regular }
        var hosts: [String: NSRunningApplication] = [:]
        var ownerByPID: [pid_t: String] = [:]
        var ownerByBundle: [String: String] = [:]
        var processes: [String: [AudioObjectID]] = [:]
        var active = Set<String>()

        // Some helpers (e.g. WeChatAppEx) also declare themselves regular applications.
        // Choose the outer app only when that container is itself running.
        let containers = regular.compactMap { app in app.bundleURL.map { ($0.path + "/", app) } }
            .sorted { $0.0.count < $1.0.count }
        for app in regular {
            let path = app.bundleURL?.path ?? ""
            let host = containers.first { path.hasPrefix($0.0) }?.1 ?? app
            let key = host.bundleIdentifier ?? host.bundleURL?.path ?? "pid-\(host.processIdentifier)"
            hosts[key] = host
            ownerByPID[app.processIdentifier] = key
            if let bundle = app.bundleIdentifier { ownerByBundle[bundle] = key }
        }

        // Chromium and Electron often put their audio service outside NSWorkspace.
        // Keep the nearest regular ancestor even when helper and host bundle IDs differ.
        func ancestor(of pid: pid_t) -> String? {
            var current = pid
            for _ in 0..<8 {
                current = HALCatalog.parent(of: current)
                guard current > 1, current != getpid() else { return nil }
                if let key = ownerByPID[current] { return key }
            }
            return nil
        }

        func resolve(_ object: AudioObjectID, _ pid: pid_t) -> String? {
            if let owner = ownerByPID[pid] { return owner }
            let bundle = HALCatalog.bundleID(object)
            if let owner = ownerByBundle[bundle] ?? ancestor(of: pid) { return owner }

            // WebKit GPU services are parented to launchd. macOS labels them with
            // the localized host name. Keep Safari separate from standalone Web Apps.
            if bundle.hasPrefix("com.apple.WebKit.") {
                guard let name = running.first(where: { $0.processIdentifier == pid })?.localizedName else { return nil }
                let candidates = hosts.compactMap { key, app -> (String, Int)? in
                    guard let host = app.localizedName, !host.isEmpty,
                          name.hasPrefix(host + " ") else { return nil }
                    return (key, host.count)
                }.sorted { $0.1 > $1.1 }
                if candidates.count > 1 && candidates[0].1 == candidates[1].1 { return nil }
                return candidates.first?.0
            }
            // Fall back to a known helper suffix when parent metadata is unavailable.
            if let range = bundle.range(of: ".helper", options: [.backwards, .caseInsensitive]),
               range.upperBound == bundle.endIndex || bundle[range.upperBound] == "." {
                return ownerByBundle[String(bundle[..<range.lowerBound])]
            }
            return nil
        }

        for object in HALCatalog.clients() {
            let pid = pid_t(bitPattern: HALCatalog.number(object, kAudioProcessPropertyPID))
            guard pid > 1, pid != getpid(), let key = resolve(object, pid) else { continue }
            processes[key, default: []].append(object)
            if HALCatalog.number(object, kAudioProcessPropertyIsRunningOutput) != 0 {
                active.insert(key)
            }
        }

        icons = icons.filter { hosts[$0.key] != nil }
        let result = hosts.map { key, app in
            let icon = icons[key] ?? app.icon ?? NSWorkspace.shared.icon(for: .application)
            icons[key] = icon
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? key
            return MixerApp(id: key, name: name, icon: icon,
                            processIDs: processes[key, default: []].sorted(), isPlaying: active.contains(key))
        }
        return result.sorted {
            if $0.isPlaying != $1.isPlaying { return $0.isPlaying }
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

private enum HALCatalog {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMain)
    }

    static func clients() -> [AudioObjectID] {
        var property = address(kAudioHardwarePropertyProcessObjectList)
        let stride = MemoryLayout<AudioObjectID>.stride
        // A client can exit or start in between the two HAL calls.
        for _ in 0..<2 {
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &bytes) == noErr,
                  bytes > 0, Int(bytes).isMultiple(of: stride) else { return [] }
            var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / stride)
            if AudioObjectGetPropertyData(system, &property, 0, nil, &bytes, &ids) == noErr {
                return Array(ids.prefix(Int(bytes) / stride))
            }
        }
        return []
    }

    static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var property = address(selector)
        var value: UInt32 = 0
        var bytes = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &bytes, &value) == noErr else { return 0 }
        return value
    }

    static func bundleID(_ object: AudioObjectID) -> String {
        var property = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var bytes = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &bytes, &value) == noErr,
              let value else { return "" }
        return value.takeRetainedValue() as String
    }

    static func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return pid_t(bitPattern: info.pbi_ppid)
    }
}

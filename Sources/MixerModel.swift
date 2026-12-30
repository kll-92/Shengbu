import AppKit
import CoreAudio
import Combine

@MainActor protocol CatalogSource {
    func scan() -> [MixerApp]
    func outputDeviceID() -> AudioObjectID
}
extension AppDiscovery: CatalogSource {}

@MainActor protocol VolumeRoute: AnyObject {
    var hasReceivedAudio: Bool { get }
    var hasCallback: Bool { get }
    var hasFormatError: Bool { get }
    func start(processes: [AudioObjectID], gain: Float) throws
    func setGain(_ gain: Float)
    func stop()
}
extension AudioEngine: VolumeRoute {}

@MainActor
final class MixerModel: ObservableObject {
    @Published private(set) var apps = [MixerApp]()
    @Published private(set) var levels = [String: Int]()
    @Published private(set) var output = "系统默认输出"
    @Published private(set) var failures = [String: String]()
    @Published private(set) var waiting = Set<String>()
    @Published var remember: Bool {
        didSet { defaults.set(remember, forKey: "remember"); save() }
    }
    var visible = false
    var onTick: (() -> Void)?
    var onChange: (() -> Void)?

    private let defaults: UserDefaults
    private let discovery: CatalogSource
    private let factory: () -> VolumeRoute
    private var device: AudioObjectID = 0
    private var timer: Timer?
    private var deviceListener: ListenerToken?
    private var playbackListener: ListenerToken?
    private var watched = Set<AudioObjectID>()
    private var refreshScheduled = false
    private var observers = [NSObjectProtocol]()
    private var lastAudible = [String: Int]()
    private var idleSince = [String: TimeInterval]()
    private var routes = [String: (engine: VolumeRoute, pids: [AudioObjectID], started: TimeInterval)]()
    private var sleeping = false
    private var busy = Set<String>()
    private var tickIndex = 0
    private var held = Set<String>()

    init(defaults: UserDefaults = .standard, source: CatalogSource? = nil,
         make: @escaping @MainActor () -> VolumeRoute = { AudioEngine() }) {
        discovery = source ?? AppDiscovery()
        factory = make
        self.defaults = defaults
        remember = defaults.object(forKey: "remember") as? Bool ?? true
        if remember, let saved = defaults.dictionary(forKey: "levels") as? [String: Int] {
            levels = saved.filter { !$0.key.hasPrefix("pid-") && (0..<100).contains($0.value) }
            let previous = defaults.dictionary(forKey: "beforeMute") as? [String: Int] ?? [:]
            lastAudible = previous.filter { levels[$0.key] == 0 && (1...100).contains($0.value) }
        }
    }

    private var outputAddress: AudioObjectPropertyAddress {
        .init(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMain)
    }

    private var processesAddress: AudioObjectPropertyAddress {
        .init(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
              mElement: kAudioObjectPropertyElementMain)
    }

    // React to first playback and new helpers without waiting for the UI refresh timer.
    // Coalesce notifications as a device or a private route is being created.
    private func needsScan() {
        guard timer != nil, !sleeping, !refreshScheduled, visible || !levels.isEmpty else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(12)) { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            if self.timer != nil { self.refresh() }
        }
    }

    private func watch(_ found: [MixerApp]) {
        guard let block = playbackListener else { return }
        let targets = Set(found.filter { levels[$0.id] != nil }.flatMap(\.processIDs))
        var property = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        for id in watched.subtracting(targets) {
            MixerListen(id, &property, block.raw, false)
            watched.remove(id)
        }
        for id in targets.subtracting(watched) {
            if MixerListen(id, &property, block.raw, true) == noErr {
                watched.insert(id)
            }
        }
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        let block = ListenerToken { [weak self] _, _ in
            DispatchQueue.main.async { if self?.timer != nil { self?.refresh() } }
        }
        var property = outputAddress
        if MixerListen(AudioObjectID(kAudioObjectSystemObject), &property, block.raw, true) == noErr {
            deviceListener = block
        }
        playbackListener = ListenerToken { [weak self] _, _ in
            DispatchQueue.main.async { self?.needsScan() }
        }
        var clients = processesAddress
        if let playbackListener {
            MixerListen(AudioObjectID(kAudioObjectSystemObject), &clients, playbackListener.raw, true)
            watch(apps)
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.sleeping = note.name == NSWorkspace.willSleepNotification
                    self.stopRoutes()
                    if !self.sleeping { self.refresh() }
                }
            })
        }
        let clock = Timer(timeInterval: 0.85, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.sleeping else { return }
                self.tickIndex &+= 1
                if self.visible || !self.levels.isEmpty { self.refresh() }
                if self.tickIndex % 2 == 0 { self.onTick?() }
            }
        }
        clock.tolerance = 0.15
        RunLoop.main.add(clock, forMode: .common)
        timer = clock
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let block = deviceListener {
            var addr = outputAddress
            MixerListen(AudioObjectID(kAudioObjectSystemObject), &addr, block.raw, false)
        }
        deviceListener = nil
        if let block = playbackListener {
            watch([])
            var addr = processesAddress
            MixerListen(AudioObjectID(kAudioObjectSystemObject), &addr, block.raw, false)
        }
        playbackListener = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        stopRoutes()
    }

    private func deviceName(_ id: AudioObjectID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var bytes = UInt32(MemoryLayout.size(ofValue: name))
        guard id != kAudioObjectUnknown, AudioObjectGetPropertyData(id, &addr, 0, nil, &bytes, &name) == noErr,
              let name else { return "系统默认输出" }
        return name.takeRetainedValue() as String
    }

    func refresh() {
        guard !sleeping else { return }
        let current = discovery.outputDeviceID()
        if device != current {
            stopRoutes()
            device = current
            output = deviceName(current)
            failures.removeAll()
        }
        let found = discovery.scan()
        watch(found)
        // Keep row positions fixed during a drag so a newly playing app cannot steal it.
        if held.isEmpty && (apps.count != found.count || !zip(apps, found).allSatisfy({
            $0.id == $1.id && $0.name == $1.name && $0.isPlaying == $1.isPlaying && $0.processIDs == $1.processIDs
        })) { apps = found }
        let ids = Set(found.map(\.id))
        for key in Array(routes.keys) where !ids.contains(key) { release(key) }
        for key in Array(failures.keys) where !ids.contains(key) { failures.removeValue(forKey: key) }
        let now = ProcessInfo.processInfo.systemUptime
        var noSignal = Set<String>()
        for app in found where levels[app.id] != nil {
            let key = app.id
            reconcile(app, now: now)
            guard let route = routes[key] else { continue }
            let elapsed = now - route.started
            if route.engine.hasFormatError || (!route.engine.hasCallback && elapsed > 6) {
                release(key)
                failures[key] = "没有收到有效的音频流，已恢复原声。请检查系统录音权限或输出设备。"
            } else if app.isPlaying && !route.engine.hasReceivedAudio && elapsed > 4 {
                noSignal.insert(key)
            }
        }
        if waiting != noSignal { waiting = noSignal }
        onChange?()
    }

    func edit(_ key: String, dragging: Bool) {
        if dragging { held.insert(key) } else { held.remove(key); save() }
    }

    func level(_ key: String) -> Int { levels[key] ?? 100 }

    func set(_ key: String, _ value: Int) {
        let next = max(0, min(100, value))
        let prev = level(key)
        if prev == next && failures[key] == nil { return }
        if prev > 0 { lastAudible[key] = prev }
        if next < 100 { levels[key] = next } else { levels.removeValue(forKey: key) }
        if (prev == 100) != (next == 100) { watch(apps) }
        if failures[key] != nil { failures.removeValue(forKey: key) }
        if next == 100 {
            release(key)
        } else if let existing = routes[key] {
            existing.engine.setGain(Float(next) / 100)
        } else if let app = apps.first(where: { $0.id == key }) {
            reconcile(app, now: ProcessInfo.processInfo.systemUptime)
        }
        if !held.contains(key) { save() }
        onChange?()
    }

    func toggleMute(_ key: String) {
        set(key, level(key) == 0 ? lastAudible[key] ?? 100 : 0)
    }

    private func reconcile(_ app: MixerApp, now: TimeInterval) {
        let key = app.id
        guard !busy.contains(key), let gain = levels[key] else { return }
        guard !app.processIDs.isEmpty, device != kAudioObjectUnknown else { release(key); return }
        if let route = routes[key], route.pids != app.processIDs { release(key) }
        guard app.isPlaying else {
            if routes[key] != nil {
                if idleSince[key] == nil { idleSince[key] = now }
                if now - (idleSince[key] ?? now) > 10 { release(key) }
            }
            return
        }
        idleSince.removeValue(forKey: key)
        guard routes[key] == nil, failures[key] == nil else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        let engine = factory()
        do {
            try engine.start(processes: app.processIDs, gain: Float(gain) / 100)
            guard let latest = levels[key], !sleeping else { engine.stop(); return }
            if latest != gain { engine.setGain(Float(latest) / 100) }
            routes[key] = (engine, app.processIDs, ProcessInfo.processInfo.systemUptime)
        } catch {
            engine.stop()
            failures[key] = error.localizedDescription
        }
    }

    private func release(_ key: String) {
        routes.removeValue(forKey: key)?.engine.stop()
        idleSince.removeValue(forKey: key)
        if waiting.contains(key) { waiting.remove(key) }
    }

    private func stopRoutes() {
        for key in Array(routes.keys) { release(key) }
    }

    func retry() {
        stopRoutes()
        failures.removeAll()
        refresh()
    }

    func restoreAll() {
        stopRoutes()
        levels.removeAll()
        watch([])
        lastAudible.removeAll()
        failures.removeAll()
        held.removeAll()
        save()
        onChange?()
    }

    func finishEdits() { held.removeAll(); save() }
    private func save() {
        if remember && !levels.isEmpty {
            let saved = levels.filter { !$0.key.hasPrefix("pid-") }
            defaults.set(saved, forKey: "levels")
            defaults.set(lastAudible.filter { saved[$0.key] == 0 }, forKey: "beforeMute")
        } else {
            defaults.removeObject(forKey: "levels")
            defaults.removeObject(forKey: "beforeMute")
        }
    }
}

private final class ListenerToken {
    let raw: UnsafeMutableRawPointer
    init(_ callback: @escaping AudioObjectPropertyListenerBlock) { raw = MixerListenerCreate(callback) }
    deinit { MixerListenerDestroy(raw) }
}

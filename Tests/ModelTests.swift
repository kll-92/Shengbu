import AppKit
import CoreAudio

@MainActor private final class TestCatalog: CatalogSource {
    var output: AudioObjectID = .max - 1
    var rows: [MixerApp] = []
    func scan() -> [MixerApp] { rows }
    func outputDeviceID() -> AudioObjectID { output }

    func app(_ id: String, _ ids: [AudioObjectID], playing: Bool = true) -> MixerApp {
        MixerApp(id: id, name: id, icon: NSImage(size: NSSize(width: 16, height: 16)),
                 processIDs: ids, isPlaying: playing)
    }
}

@MainActor private final class TestRoute: VolumeRoute {
    var hasReceivedAudio = true
    var hasCallback = true
    var hasFormatError = false
    var failStart = false
    var onStart: (() -> Void)?
    private(set) var ids: [AudioObjectID] = []
    private(set) var gains: [Float] = []
    private(set) var stops = 0

    func start(processes: [AudioObjectID], gain: Float) throws {
        precondition(ids.isEmpty && stops == 0)
        ids = processes
        gains.append(gain)
        onStart?()
        if failStart { throw NSError(domain: "TestRoute", code: 1) }
    }

    func setGain(_ gain: Float) {
        precondition(!ids.isEmpty && stops == 0)
        gains.append(gain)
    }

    func stop() {
        stops += 1
        precondition(stops == 1, "Route released twice")
    }
}

@MainActor private final class RouteLog {
    private(set) var entries: [TestRoute] = []
    var failNext = false
    var onNextStart: (() -> Void)?
    var last: TestRoute { entries.last! }
    var count: Int { entries.count }

    func make() -> VolumeRoute {
        let entry = TestRoute()
        entry.failStart = failNext
        entry.onStart = onNextStart
        failNext = false
        onNextStart = nil
        entries.append(entry)
        return entry
    }
}

@main @MainActor
private enum ModelTests {
    static func main() {
        let suite = "MixerTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = TestCatalog()
        let log = RouteLog()
        let a = "test.player.one", b = "test.player.two"
        let model = MixerModel(defaults: defaults, source: catalog, make: { log.make() })
        func saved() -> [String: Int] { defaults.dictionary(forKey: "levels") as? [String: Int] ?? [:] }

        let one = catalog.app(a, [20, 21])
        let two = catalog.app(b, [50])
        catalog.rows = [catalog.app(a, [], playing: false), two]
        model.refresh()
        model.set(a, 35)
        catalog.rows = [catalog.app(a, [20, 21], playing: false), two]
        model.refresh()
        precondition(log.count == 0 && model.level(a) == 35 && model.level(b) == 100)
        catalog.rows = [one, two]
        model.refresh()
        let first = log.last
        precondition(log.count == 1 && first.ids == [20, 21] && first.gains == [0.35])
        model.set(b, 77)
        let second = log.last
        model.toggleMute(a)
        model.toggleMute(a)
        model.set(a, 10)
        precondition(log.count == 2 && first.gains == [0.35, 0, 0.35, 0.1])
        precondition(second.ids == [50] && second.gains == [0.77])
        model.set(a, 101)
        precondition(first.stops == 1 && model.level(a) == 100 && second.stops == 0)
        model.set(b, -3)
        precondition(second.gains.last == 0)
        model.toggleMute(b)
        precondition(second.gains.last == 0.77)
        print("PASS: deferred start, isolated gains, mute/restore, clamping, release at 100%")

        catalog.rows = [one, catalog.app(b, [51])]
        model.refresh()
        let replacement = log.last
        precondition(second.stops == 1 && replacement.ids == [51] && replacement.gains == [0.77])
        model.refresh()
        precondition(log.count == 3)
        catalog.output -= 1
        model.refresh()
        let switched = log.last
        precondition(log.count == 4 && replacement.stops == 1 && switched.gains == [0.77])
        catalog.output = 0
        model.refresh()
        precondition(switched.stops == 1 && log.count == 4)
        catalog.output = .max - 1
        model.refresh()
        precondition(log.count == 5)
        catalog.rows = [one]
        model.refresh()
        precondition(log.last.stops == 1 && model.level(b) == 77)
        catalog.rows = [one, two]
        model.refresh()
        precondition(log.count == 6 && log.last.ids == [50] && log.last.gains == [0.77])
        model.restoreAll()
        precondition(log.last.stops == 1 && saved().isEmpty && model.level(b) == 100)
        print("PASS: process replacement, output switch, loss/recovery, app exit/relaunch, restore all")

        log.failNext = true
        model.set(a, 23)
        precondition(log.last.stops == 1 && model.failures[a] != nil)
        let failedCount = log.count
        model.refresh()
        precondition(log.count == failedCount, "A failure must not trigger a prompt loop")
        model.retry()
        precondition(log.count == failedCount + 1 && model.failures.isEmpty && log.last.gains == [0.23])
        log.last.hasFormatError = true
        model.refresh()
        precondition(log.last.stops == 1 && model.failures[a] != nil)
        model.set(a, 23)
        precondition(model.failures.isEmpty && log.last.stops == 0)
        model.stop()
        precondition(log.last.stops == 1)
        model.restoreAll()
        print("PASS: startup failure, explicit retry, runtime format failure, shutdown")

        // A permission dialog can run a nested event loop during route startup.
        log.onNextStart = { model.set(a, 12) }
        model.set(a, 44)
        precondition(log.last.gains == [0.44, 0.12] && saved()[a] == 12)
        log.onNextStart = { model.set(b, 100) }
        model.set(b, 15)
        precondition(log.last.stops == 1 && model.level(b) == 100)
        model.edit(a, dragging: true)
        model.set(a, 20)
        catalog.rows = [two, one]
        model.refresh()
        precondition(model.apps.first?.id == a && saved()[a] == 12)
        model.edit(a, dragging: false)
        model.refresh()
        precondition(model.apps.first?.id == b && saved()[a] == 20)
        model.set("pid-3333", 50)
        precondition(saved() == [a: 20])
        model.stop()

        defaults.set([a: 20, "pid-33": 5, "below": -1, "above": 110, "default": 100], forKey: "levels")
        let restored = MixerModel(defaults: defaults, source: catalog, make: { log.make() })
        precondition(restored.levels == [a: 20])
        restored.toggleMute(a)
        let mutedOnLaunch = MixerModel(defaults: defaults, source: catalog, make: { log.make() })
        precondition(mutedOnLaunch.level(a) == 0)
        mutedOnLaunch.toggleMute(a)
        precondition(mutedOnLaunch.level(a) == 20)
        restored.toggleMute(a)
        restored.refresh()
        precondition(log.last.ids == [20, 21] && log.last.gains == [0.2])
        restored.remember = false
        precondition(saved().isEmpty && restored.level(a) == 20)
        let fresh = MixerModel(defaults: defaults, source: catalog, make: { log.make() })
        precondition(!fresh.remember && fresh.levels.isEmpty)
        restored.stop()
        precondition(log.entries.allSatisfy { $0.stops == 1 })
        print("PASS: edits during startup, drag stability, persistence, invalid record filtering, opt-out")
    }
}

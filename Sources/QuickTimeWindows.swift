import AppKit
import Combine

struct MovieWindow: Identifiable, Equatable {
    let id: Int
    let name: String
    let volume: Int
    let muted: Bool
    let playing: Bool
}

@MainActor
final class QuickTimeWindows: ObservableObject {
    @Published private(set) var windows: [MovieWindow] = []
    @Published private(set) var error: String?
    var hasChanges: Bool { !originals.isEmpty }

    private let queue = DispatchQueue(label: "mixer.quicktime.events", qos: .userInitiated)
    private var application: NSRunningApplication?
    private var latest: [Int: MovieState] = [:]
    private var originals: [Int: MovieState] = [:]
    private var pending: [Int: MovieState] = [:]
    private var revision = 0
    private var reading = false
    private var writing = false

    private func runningPlayer() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.QuickTimePlayerX")
            .first { !$0.isTerminated && $0.isFinishedLaunching }
    }

    func refresh() {
        let player = runningPlayer()
        if player != application {
            clearSession()
            application = player
        }
        guard let player, !reading, !writing, pending.isEmpty else { return }
        let remote = MovieRemote(pid: player.processIdentifier)
        let version = revision
        reading = true
        queue.async {
            let result = Result { try remote.movies() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading = false
                // Leave a slider alone if the user moved it while we were reading.
                guard version == self.revision else { return }
                switch result {
                case .success(let states):
                    self.latest = Dictionary(states.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    self.originals = self.originals.filter { self.latest[$0.key] != nil }
                    let list = states.map(\.window)
                    if list != self.windows { self.windows = list }
                    self.error = nil
                case .failure(let error):
                    self.error = MovieRemote.explain(error)
                }
            }
        }
    }

    func setVolume(id: Int, volume: Int) {
        guard let player = application, !player.isTerminated, var state = latest[id],
              let index = windows.firstIndex(where: { $0.id == id }) else { return }
        let value = Double(max(0, min(100, volume))) / 100
        guard state.gain != value || state.muted != (value == 0) else { return }
        revision += 1
        if originals[id] == nil { originals[id] = state }
        state.gain = value
        state.muted = value == 0
        latest[id] = state
        pending[id] = state
        windows[index] = state.window
        scheduleWrite()
    }

    private func scheduleWrite() {
        guard !writing, !pending.isEmpty else { return }
        writing = true
        // Coalesce all changes for each window, including the last one on mouse-up.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40)) { [weak self] in
            guard let self else { return }
            guard !self.pending.isEmpty, let player = self.application, !player.isTerminated else {
                self.writing = false
                return
            }
            let changes = Array(self.pending.values)
            self.pending.removeAll()
            let version = self.revision
            let remote = MovieRemote(pid: player.processIdentifier)
            self.queue.async {
                let issue = remote.write(changes)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.writing = false
                    if version == self.revision { self.error = issue }
                    self.scheduleWrite()
                }
            }
        }
    }

    func restoreAll() {
        revision += 1
        pending.removeAll()
        guard !originals.isEmpty else { return }
        guard let player = application, !player.isTerminated else {
            clearSession()
            return
        }
        let remote = MovieRemote(pid: player.processIdentifier)
        let changes = Array(originals.values)
        // Drain in-flight writes first. The same method runs at application termination.
        error = queue.sync { remote.write(changes) }
        guard error == nil else { return }
        for original in changes {
            latest[original.id] = original
            if let index = windows.firstIndex(where: { $0.id == original.id }) {
                windows[index] = original.window
            }
        }
        originals.removeAll()
    }

    func stop() {
        restoreAll()
        clearSession()
    }

    private func clearSession() {
        revision += 1
        application = nil
        originals.removeAll()
        latest.removeAll()
        pending.removeAll()
        windows = []
        error = nil
    }
}

private struct MovieState {
    let id: Int
    let name: String
    var gain: Double
    var muted: Bool
    let playing: Bool

    var window: MovieWindow {
        MovieWindow(id: id, name: name, volume: Int((gain * 100).rounded()), muted: muted, playing: playing)
    }
}

// Native Apple Events from QuickTimePlayerX.sdef and CocoaStandard.sdef. A PID
// address never launches QuickTime. An ID-based specifier survives window reordering.
private struct MovieRemote {
    typealias Descriptor = NSAppleEventDescriptor
    let pid: pid_t

    private func code(_ value: String) -> OSType {
        value.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }

    private func object(_ kind: String, _ form: String, _ value: Descriptor,
                        in container: Descriptor = .null()) throws -> Descriptor {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: code(kind)), forKeyword: code("want"))
        record.setDescriptor(Descriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(value, forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        guard let spec = record.coerce(toDescriptorType: code("obj ")) else { throw failure(-1700) }
        return spec
    }

    private func property(_ key: String, of container: Descriptor) throws -> Descriptor {
        try object("prop", "prop", Descriptor(typeCode: code(key)), in: container)
    }

    private func document(_ id: Int) throws -> Descriptor {
        let window = try object("cwin", "ID  ", Descriptor(int32: Int32(id)))
        return try property("docu", of: window)
    }

    @discardableResult
    private func request(_ key: String, of container: Descriptor, set value: Descriptor? = nil) throws -> Descriptor {
        let event = Descriptor(eventClass: code("core"), eventID: code(value == nil ? "getd" : "setd"),
                               targetDescriptor: Descriptor(processIdentifier: pid), returnID: -1, transactionID: 0)
        event.setParam(try property(key, of: container), forKeyword: code("----"))
        if let value { event.setParam(value, forKeyword: code("data")) }
        let reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 1.5)
        if let number = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value, number != 0 {
            throw failure(Int(number))
        }
        if value != nil { return .null() }
        guard let result = reply.paramDescriptor(forKeyword: code("----")),
              result.descriptorType != code("null"),
              !(result.descriptorType == code("type") && result.typeCodeValue == code("msng")) else {
            throw failure(-1728)
        }
        return result
    }

    func movies() throws -> [MovieState] {
        var ordinal = code("all ")
        guard let all = Descriptor(descriptorType: code("abso"), bytes: &ordinal, length: 4) else {
            throw failure(-1700)
        }
        let ids = try request("ID  ", of: object("cwin", "indx", all))
        var result: [MovieState] = []
        for offset in 0..<ids.numberOfItems {
            guard let entry = ids.atIndex(offset + 1), entry.int32Value > 0 else { continue }
            let id = Int(entry.int32Value)
            do {
                let doc = try document(id)
                let gain = try request("volu", of: doc).doubleValue
                guard gain.isFinite, (0...1).contains(gain) else { continue }
                result.append(try MovieState(id: id, name: request("pnam", of: doc).stringValue ?? "QuickTime",
                                             gain: gain, muted: request("mute", of: doc).booleanValue,
                                             playing: request("play", of: doc).booleanValue))
            } catch where [-1728, -1700, -1708, -10006].contains((error as NSError).code) {
                // Skip panels without a playable movie and windows closed during the query.
                continue
            }
        }
        return result
    }

    func write(_ changes: [MovieState]) -> String? {
        for state in changes {
            do {
                let doc = try document(state.id)
                try request("volu", of: doc, set: Descriptor(double: state.gain))
                try request("mute", of: doc, set: Descriptor(boolean: state.muted))
            } catch where (error as NSError).code == -1728 {
                continue
            } catch {
                return Self.explain(error)
            }
        }
        return nil
    }

    private func failure(_ number: Int) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: number)
    }

    static func explain(_ error: Error) -> String {
        switch (error as NSError).code {
        case -1743, -1744, -10004: return "请在系统设置的「隐私与安全性 → 自动化」中允许控制 QuickTime Player。"
        case -600, -609: return "QuickTime Player 已退出。"
        case -1712: return "QuickTime Player 暂时无响应，请稍后重试。"
        default: return "无法读写 QuickTime 窗口的音量（\((error as NSError).code)）。"
        }
    }
}

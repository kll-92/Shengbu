import AppKit
import Foundation

struct BrowserRow: Identifiable, Equatable {
    struct Key: Hashable { let session: UUID; let window: Int }
    let id: Key
    let info: ChromeWindowInfo
    let number: Int
    let volume: Int
}

@MainActor
final class ChromeWindows: ObservableObject {
    @Published private(set) var windows: [BrowserRow] = []
    @Published private(set) var enabled = false
    @Published private(set) var connected = false
    @Published private(set) var status: String?
    private var listener: MessageListener?
    private var seen = [UUID: TimeInterval]()
    private var nextNumber = 1
    private static let key = "chromeEnabled"
    private var lastNonzero = [BrowserRow.Key: Int]()

    var hasChanges: Bool { windows.contains { $0.volume != 100 } }
    private var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    private var manifest: URL {
        support.appendingPathComponent("Google/Chrome/NativeMessagingHosts/\(ChromeIPC.host).json")
    }
    private var destination: URL { support.appendingPathComponent("声部/ChromeWindows") }

    init(testing: Bool = false) {
        if testing || UserDefaults.standard.bool(forKey: Self.key) { listen() }
    }

    private func listen() {
        if listener == nil {
            listener = MessageListener(ChromeIPC.main) { [weak self] data, code in
                guard let packet = try? JSONDecoder().decode(ChromeConnection.self, from: data),
                      packet.report.valid else { return }
                self?.accept(packet, closed: code == 2)
            }
        }
        enabled = listener != nil
        status = enabled ? nil : "无法连接窗口控制服务，请退出其他正在运行的声部。"
    }

    private func accept(_ packet: ChromeConnection, closed: Bool) {
        let session = packet.session
        if closed { removeSession(session); return }
        seen[session] = ProcessInfo.processInfo.systemUptime
        let old = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        var rows = windows.filter { $0.id.session != session }
        for info in packet.report.windows.sorted(by: { $0.id < $1.id }) {
            let key = BrowserRow.Key(session: session, window: info.id)
            let number = old[key]?.number ?? nextNumber
            if old[key] == nil { nextNumber += 1 }
            rows.append(BrowserRow(id: key, info: info, number: number, volume: old[key]?.volume ?? 100))
        }
        rows.sort { $0.number < $1.number }
        if rows != windows {
            windows = rows
            lastNonzero = lastNonzero.filter { pair in rows.contains { $0.id == pair.key } }
        }
        if !connected { connected = true }
        send(session)
    }

    private func send(_ session: UUID) {
        let selected = windows.filter { $0.id.session == session && $0.volume < 100 }
        let values = Dictionary(uniqueKeysWithValues: selected.map { (String($0.id.window), $0.volume) })
        _ = ChromeIPC.send(WindowVolumes(volumes: values), to: ChromeIPC.client(session))
    }

    private func removeSession(_ session: UUID) {
        seen.removeValue(forKey: session)
        windows.removeAll { $0.id.session == session }
        lastNonzero = lastNonzero.filter { $0.key.session != session }
        connected = !seen.isEmpty
        if !connected { nextNumber = 1 }
    }

    func expire() {
        let now = ProcessInfo.processInfo.systemUptime
        for (id, time) in seen where now - time > 13 { removeSession(id) }
    }

    func set(_ key: BrowserRow.Key, _ value: Int) {
        guard let i = windows.firstIndex(where: { $0.id == key }) else { return }
        let row = windows[i]
        let volume = min(100, max(0, value))
        if row.volume == volume { return }
        if row.volume > 0 { lastNonzero[row.id] = row.volume }
        windows[i] = BrowserRow(id: key, info: row.info, number: row.number, volume: volume)
        send(key.session)
    }

    func toggleMute(_ row: BrowserRow) {
        set(row.id, row.volume == 0 ? lastNonzero[row.id] ?? 100 : 0)
    }

    func restoreAll() {
        windows = windows.map { BrowserRow(id: $0.id, info: $0.info, number: $0.number, volume: 100) }
        lastNonzero.removeAll()
        for id in seen.keys { send(id) }
    }

    // An explicit button press is required before installing anything in the user's Chrome profile.
    func prepare() {
        do {
            let fm = FileManager.default
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ShengbuChromeHost")
            guard let source = Bundle.main.url(forResource: "ChromeWindows", withExtension: nil),
                  fm.isExecutableFile(atPath: helper.path) else {
                status = "找不到扩展组件，请使用完整的声部.app。"; return
            }
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for file in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            where ["json", "js", "png"].contains(file.pathExtension) {
                try Data(contentsOf: file).write(to: destination.appendingPathComponent(file.lastPathComponent), options: .atomic)
            }
            let json: [String: Any] = [
                "name": ChromeIPC.host, "description": "声部 · Chrome 窗口音量",
                "path": helper.path, "type": "stdio", "allowed_origins": [ChromeIPC.origin]
            ]
            try fm.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: manifest, options: .atomic)
            UserDefaults.standard.set(true, forKey: Self.key)
            listen()
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch { status = "准备 Chrome 扩展失败，\(error.localizedDescription)" }
    }

    func disable() {
        do {
            if FileManager.default.fileExists(atPath: manifest.path) {
                let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any]
                if obj?["allowed_origins"] as? [String] == [ChromeIPC.origin] {
                    try FileManager.default.removeItem(at: manifest)
                }
            }
            stop()
            UserDefaults.standard.set(false, forKey: Self.key)
            enabled = false
            status = "已断开。可在 Chrome 的扩展程序页面移除「声部」。"
        } catch { status = error.localizedDescription }
    }

    func stop() {
        restoreAll()
        listener = nil
        for id in Array(seen.keys) { removeSession(id) }
    }
}

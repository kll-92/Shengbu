import Foundation

struct ChromeWindowInfo: Codable, Equatable {
    let id: Int
    let tabs: Int
    let playing: Bool
    let active: Bool
}

struct ChromeReport: Codable {
    let windows: [ChromeWindowInfo]
    var valid: Bool {
        windows.count <= 512 && Set(windows.map(\.id)).count == windows.count &&
        windows.allSatisfy { (0 ... Int(Int32.max)).contains($0.id) && (0...100_000).contains($0.tabs) }
    }
}

struct ChromeConnection: Codable {
    let session: UUID
    let report: ChromeReport
}

struct WindowVolumes: Codable, Equatable {
    let volumes: [String: Int]
    var valid: Bool {
        volumes.count <= 512 && volumes.allSatisfy { Int32($0.key) != nil && (0...100).contains($0.value) }
    }
}

enum ChromeIPC {
    static let host = "local.shengbu.mixer"
    static let origin = "chrome-extension://cbobljieaieffnaooaklddklppaaaemd/"
    static let main = host + ".windows.\(getuid())"
    static func client(_ id: UUID) -> String { main + "." + id.uuidString }

    static func send<T: Encodable>(_ message: T, to name: String, code: Int32 = 1) -> Bool {
        guard let messageData = try? JSONEncoder().encode(message),
              let port = CFMessagePortCreateRemote(nil, name as CFString) else { return false }
        return CFMessagePortSendRequest(port, code, messageData as CFData, 0.03, 0, nil, nil) == kCFMessagePortSuccess
    }
}

final class MessageListener {
    private var port: CFMessagePort?
    private let callback: (Data, Int32) -> Void

    init?(_ name: String, _ callback: @escaping (Data, Int32) -> Void) {
        self.callback = callback
        var ctx = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        var unused = DarwinBoolean(false)
        guard let local = CFMessagePortCreateLocal(nil, name as CFString, { _, id, data, context in
            guard let context, let data, CFDataGetLength(data) <= 128 * 1024 else { return nil }
            let listener = Unmanaged<MessageListener>.fromOpaque(context).takeUnretainedValue()
            listener.callback(data as Data, id)
            return nil
        }, &ctx, &unused), !unused.boolValue else { return nil }
        self.port = local
        CFMessagePortSetDispatchQueue(local, .main)
    }

    deinit { if let port { CFMessagePortInvalidate(port) } }
}

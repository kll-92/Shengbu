import Foundation
import Darwin

// Chrome's native messaging transport uses one little-endian length-prefixed JSON value per frame.
guard CommandLine.arguments.dropFirst().first == ChromeIPC.origin else { exit(2) }
signal(SIGPIPE, SIG_IGN)
let session = UUID()
let input = FileHandle.standardInput
let output = FileHandle.standardOutput
var sent: WindowVolumes?

func deliver(_ state: WindowVolumes) {
    guard state != sent, state.valid, let data = try? JSONEncoder().encode(state) else { return }
    var count = UInt32(data.count).littleEndian
    var frame = withUnsafeBytes(of: &count) { Data($0) }
    frame.append(data)
    do { try output.write(contentsOf: frame); sent = state }
    catch { exit(1) }
}

let listener = MessageListener(ChromeIPC.client(session)) { data, _ in
    guard let state = try? JSONDecoder().decode(WindowVolumes.self, from: data) else { return }
    deliver(state)
}
guard listener != nil else { exit(3) }

func readFrameBytes(_ count: Int) -> Data? {
    var result = Data()
    while result.count < count {
        guard let chunk = try? input.read(upToCount: count - result.count), !chunk.isEmpty else { return nil }
        result.append(chunk)
    }
    return result
}

DispatchQueue.global(qos: .userInitiated).async {
    while let header = readFrameBytes(4) {
        let count = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
        guard count > 0, count <= 96 * 1024, let frame = readFrameBytes(count),
              let report = try? JSONDecoder().decode(ChromeReport.self, from: frame), report.valid else { break }
        let payload = ChromeConnection(session: session, report: report)
        if !ChromeIPC.send(payload, to: ChromeIPC.main) {
            DispatchQueue.main.async { deliver(WindowVolumes(volumes: [:])) }
        }
    }
    _ = ChromeIPC.send(ChromeConnection(session: session, report: ChromeReport(windows: [])), to: ChromeIPC.main, code: 2)
    exit(0)
}
dispatchMain()

import Darwin
import Foundation

// Launches only the native helper. It neither opens Chrome nor installs a host.
// Pass the absolute or relative path to the built ShengbuChromeHost executable.
private struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func check(_ condition: Bool, _ reason: String) throws {
    if !condition { throw TestFailure(reason) }
}

@MainActor
private func waitFor(_ description: String, until done: () throws -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 4
    while try !done() {
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            throw TestFailure("Timeout waiting for \(description)")
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

@MainActor
private final class MockChrome {
    let helper = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var incoming = Data()

    init(_ url: URL, origin: String = ChromeIPC.origin) throws {
        helper.executableURL = url
        helper.arguments = [origin]
        helper.standardInput = input
        helper.standardOutput = output
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {
            throw TestFailure("Unable to configure stdout pipe")
        }
        try helper.run()
    }

    deinit {
        try? input.fileHandleForWriting.close()
        if helper.isRunning { helper.terminate() }
    }

    func report(_ windows: [ChromeWindowInfo]) throws {
        let data = try JSONEncoder().encode(ChromeReport(windows: windows))
        let header = withUnsafeBytes(of: UInt32(data.count).littleEndian) { Data($0) }
        // The helper must also handle short reads.
        for chunk in [header.prefix(2), header.dropFirst(2), data.prefix(3), data.dropFirst(3)] {
            try input.fileHandleForWriting.write(contentsOf: chunk)
        }
    }

    func expect(_ values: [String: Int]) async throws {
        try await waitFor("native output \(values)") {
            var bytes = [UInt8](repeating: 0, count: 8192)
            let capacity = bytes.count
            let n = Darwin.read(output.fileHandleForReading.fileDescriptor, &bytes, capacity)
            if n > 0 { incoming.append(contentsOf: bytes.prefix(n)) }
            if n == 0 { throw TestFailure("Helper closed stdout unexpectedly") }
            if n < 0 && errno != EAGAIN && errno != EINTR { throw TestFailure("Pipe read error") }
            guard incoming.count >= 4 else { return false }
            let size = Int(incoming.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            try check(size > 0 && size < 96 * 1024, "Invalid output frame")
            guard incoming.count >= 4 + size else { return false }
            let payload = incoming.dropFirst(4).prefix(size)
            let result = try JSONDecoder().decode(WindowVolumes.self, from: payload)
            try check(result.volumes == values, "Expected \(values), received \(result.volumes)")
            incoming.removeFirst(4 + size)
            return true
        }
    }

    func finish(exitStatus: Int32 = 0) async throws {
        try input.fileHandleForWriting.close()
        try await waitFor("helper shutdown") { !helper.isRunning }
        try check(helper.terminationStatus == exitStatus, "Helper exited with \(helper.terminationStatus)")
    }
}

@main
private struct ChromeTests {
    @MainActor static func main() async {
        signal(SIGPIPE, SIG_IGN)
        do {
            guard CommandLine.arguments.count == 2 else {
                throw TestFailure("Usage: ChromeTests /path/to/ShengbuChromeHost")
            }
            try await run(URL(fileURLWithPath: CommandLine.arguments[1]))
            print("PASS native Chrome messaging, window isolation, mute, restore, validation and shutdown")
        } catch {
            fputs("FAIL \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor static func run(_ path: URL) async throws {
        let mixer = ChromeWindows(testing: true)
        try check(mixer.enabled, "Cannot register test listener. Quit any active Chrome bridge and check sandbox permissions.")
        defer { mixer.stop() }

        let invalid = try MockChrome(path, origin: "chrome-extension://invalid/")
        try await invalid.finish(exitStatus: 2)

        let low = ChromeWindowInfo(id: 51, tabs: 2, playing: true, active: false)
        let high = ChromeWindowInfo(id: 99, tabs: 3, playing: false, active: true)
        let one = try MockChrome(path)
        try one.report([high, low])
        try await waitFor("two visible windows") { mixer.connected && mixer.windows.count == 2 }
        try await one.expect([:])
        try check(mixer.windows.map(\.info) == [low, high], "Window ordering or payload mismatch")
        let first = mixer.windows[0]
        mixer.set(first.id, 37)
        try await one.expect(["51": 37])
        mixer.toggleMute(mixer.windows[0])
        try await one.expect(["51": 0])
        mixer.toggleMute(mixer.windows[0])
        try await one.expect(["51": 37])
        mixer.set(mixer.windows[1].id, 52)
        try await one.expect(["51": 37, "99": 52])

        // A second profile is allowed to reuse a Chrome window ID.
        let two = try MockChrome(path)
        try two.report([low])
        try await waitFor("second profile") { mixer.windows.count == 3 }
        try await two.expect([:])
        try check(mixer.windows[2].id != first.id, "Profile IDs collided")
        mixer.set(mixer.windows[2].id, 23)
        try await two.expect(["51": 23])
        try one.report([low])
        try await waitFor("one window closed") { mixer.windows.count == 2 }
        try await one.expect(["51": 37])
        try check(mixer.windows.map(\.volume) == [37, 23], "Profile levels changed unexpectedly")
        mixer.restoreAll()
        try await one.expect([:])
        try await two.expect([:])
        try check(!mixer.hasChanges, "Reset did not restore all windows")

        try two.report([low, low]) // Duplicate IDs are invalid, so the helper should exit.
        try await waitFor("invalid session removed") { mixer.windows.count == 1 }
        try await two.finish()
        try check(mixer.connected && mixer.windows[0].id == first.id, "Wrong session removed")
        try await one.finish()
        try await waitFor("final disconnect") { !mixer.connected && mixer.windows.isEmpty }

        // Explicit stop must restore media even when Chrome remains open.
        let three = try MockChrome(path)
        try three.report([low])
        try await waitFor("final profile") { mixer.windows.count == 1 }
        try await three.expect([:])
        mixer.set(mixer.windows[0].id, 0)
        try await three.expect(["51": 0])
        mixer.stop()
        try await three.expect([:])
        try await three.finish()
    }
}

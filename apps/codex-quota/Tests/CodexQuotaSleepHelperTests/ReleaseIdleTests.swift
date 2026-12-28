import Darwin
import Foundation
import Testing

struct ReleaseIdleTests {
    // The SwiftPM executable sits beside the test bundle, not inside its MacOS folder.
    private func probe(_ directory: URL) throws -> Process {
        final class TestMarker: NSObject {}
        let bundle = Bundle(for: TestMarker.self)
        let helper = bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("CodexQuotaSleepHelper")
        let task = Process()
        task.executableURL = helper
        task.arguments = ["--check-release-idle"]
        task.environment = ["TMPDIR": directory.path]
        task.standardOutput = Pipe()
        task.standardError = FileHandle.nullDevice
        try task.run()
        return task
    }

    @Test(arguments: [false, true])
    func releaseProbeTicksInAnIsolatedDirectory(unexpectedInput: Bool) async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        let task = try probe(directory)
        defer { if task.isRunning { task.terminate() } }
        // Require two live, unbuffered ticks before terminating or injecting an error.
        let pipe = try #require(task.standardOutput as? Pipe)
        let reader = pipe.fileHandleForReading
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let tick = Data("idle-tick\n".utf8)
        var data = Data()
        for _ in 0..<80 {
            if !task.isRunning || data.count >= tick.count * 2 { break }
            if poll(&descriptor, 1, 0) > 0 {
                data.append(reader.availableData)
            } else {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        try #require(task.isRunning)
        try #require(data.starts(with: tick + tick))
        let children = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let root = try #require(children.first { $0.lastPathComponent.hasPrefix("CodexQuotaSleepIdle-") })
        #expect(try manager.contentsOfDirectory(atPath: root.path).isEmpty)
        let unexpected = root.appendingPathComponent("unexpected")
        if unexpectedInput {
            try Data("sentinel".utf8).write(to: unexpected)
        } else {
            task.terminate()
        }
        for _ in 0..<50 {
            if !task.isRunning { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(!task.isRunning)
        #expect(task.terminationReason == .exit)
        if unexpectedInput {
            #expect(task.terminationStatus != 0)
            #expect(try Data(contentsOf: unexpected) == Data("sentinel".utf8))
        } else {
            #expect(task.terminationStatus == 0)
            #expect(!manager.fileExists(atPath: root.path))
        }
    }
}

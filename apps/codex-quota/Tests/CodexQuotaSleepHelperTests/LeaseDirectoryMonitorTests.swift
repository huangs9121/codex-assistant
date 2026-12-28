import Foundation
import Testing
@testable import CodexQuotaSleepHelper

@MainActor
struct LeaseDirectoryMonitorTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }

    @Test func tracksAtomicReplacementAndRemovalWithoutPolling() async throws {
        let dir = try directory()
        let lease = dir.appendingPathComponent("lease")
        var snapshots: [String] = []
        let monitor = LeaseDirectoryMonitor {
            snapshots.append((try? String(contentsOf: lease, encoding: .utf8)) ?? "missing")
        }
        defer { monitor.stop(); try? FileManager.default.removeItem(at: dir) }
        for _ in 0..<8 { try #require(monitor.watch(directory: dir.path, uid: getuid())) }
        func expectNext(_ value: String) async throws {
            for _ in 0..<50 {
                if snapshots.last == value { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            Issue.record("Missed lease change: \(value)")
        }
        try await expectNext("missing")
        for text in ["enabled", "renewed", "disabled"] {
            try Data(text.utf8).write(to: lease, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lease.path)
            try await expectNext(text)
        }
        try FileManager.default.removeItem(at: lease)
        try await expectNext("missing")
        try await Task.sleep(for: .milliseconds(250))
        #expect(snapshots == ["missing", "enabled", "renewed", "disabled", "missing"])
    }

    @Test func rejectsWrongOwnerPermissionsAndSymbolicLinks() throws {
        let dir = try directory()
        let link = dir.appendingPathComponent("link")
        let monitor = LeaseDirectoryMonitor {}
        defer { monitor.stop(); try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        #expect(!monitor.watch(directory: link.path, uid: getuid()))
        #expect(!monitor.watch(directory: dir.path, uid: getuid() &+ 1))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        #expect(!monitor.watch(directory: dir.path, uid: getuid()))
    }
}

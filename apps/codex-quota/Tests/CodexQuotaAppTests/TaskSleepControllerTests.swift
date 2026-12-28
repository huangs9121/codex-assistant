import Foundation
import Testing
@testable import CodexQuotaApp

@MainActor
struct TaskSleepControllerTests {
    private func withHelpers(_ test: (URL, URL) async throws -> Void) async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundled")
        let installed = root.appendingPathComponent("installed")
        try Data("new".utf8).write(to: bundled)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundled.path)
        // Equal lengths ensure a size-only check cannot pass.
        try Data("old".utf8).write(to: installed)
        try await test(bundled, installed)
    }

    @Test func runningOldHelperIsUpdatedOnceAndCurrentHelperIsReused() async throws {
        try await withHelpers { bundled, installed in
            var installs = 0
            for serviceReady in [true, true, false] {
                try await TaskSleepController.ensureCurrentHelper(
                    bundled: bundled, installed: installed, serviceReady: serviceReady
                ) {
                    installs += 1
                    try Data(contentsOf: bundled).write(to: installed)
                }
                #expect(installs == (serviceReady ? 1 : 2))
            }
        }
    }

    @Test func successWithoutReplacingTheOldHelperIsRejected() async throws {
        try await withHelpers { bundled, installed in
            var installs = 0
            do {
                try await TaskSleepController.ensureCurrentHelper(
                    bundled: bundled, installed: installed, serviceReady: true
                ) { installs += 1 }
                Issue.record("An outdated helper was accepted after installation")
            } catch TaskSleepController.ControllerError.authorizationFailed {}
            #expect(installs == 1)
        }
    }

    @Test func missingBundledHelperDoesNotRequestAuthorization() async throws {
        try await withHelpers { bundled, installed in
            try FileManager.default.removeItem(at: bundled)
            do {
                try await TaskSleepController.ensureCurrentHelper(
                    bundled: bundled, installed: installed, serviceReady: true
                ) { Issue.record("Unexpected authorization") }
                Issue.record("Accepted an incomplete bundle")
            } catch TaskSleepController.ControllerError.bundledHelperMissing {}
        }
    }
}

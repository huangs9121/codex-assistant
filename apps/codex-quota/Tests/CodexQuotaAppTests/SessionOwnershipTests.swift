import Foundation
import CodexQuotaCore
import Testing
@testable import CodexQuotaApp

struct SessionOwnershipTests {
    private func withLocks(_ body: (URL, URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent(UUID().uuidString + ".lock")
        let second = root.appendingPathComponent(UUID().uuidString + ".lock")
        try Data().write(to: first)
        try Data().write(to: second)
        try Data().write(to: root.appendingPathComponent("not-a-thread.lock"))
        try body(root, first, second)
    }

    @Test func ownershipIsReadAgainWhenTheSameLockChangesHands() throws {
        try withLocks { root, first, second in
            let id = first.deletingPathExtension().lastPathComponent
            let otherID = second.deletingPathExtension().lastPathComponent
            for pid in [17, 18] {
                var calls = 0
                let result = TaskStatusController.sessionOwnership(in: root) { tool, args, partial in
                    calls += 1
                    if tool == "/usr/sbin/lsof" {
                        #expect(partial && args.contains("-X"))
                        let names = args.suffix(2).map { URL(fileURLWithPath: $0).lastPathComponent }
                        #expect(Set(names) == [first.lastPathComponent, second.lastPathComponent])
                        #expect(!args.contains(where: { $0.hasSuffix("not-a-thread.lock") }))
                        return "p9\nn\(first.path)\np\(pid)\nn\(first.path)\np31\nn\(second.path)\n"
                    }
                    #expect(tool == "/bin/ps" && !partial)
                    #expect(Set((args.last ?? "").split(separator: ",")) == [Substring(String(pid)), "31"])
                    return "\(pid) ttys003 /bin/codex codex\n31 ?? /bin/codex codex app-server\n"
                }
                #expect(calls == 2)
                #expect(result.owned == [id, otherID])
                #expect(result.cli == [id: CodexCLIProcess(pid: pid, tty: "ttys003")])
            }
        }
    }

    @Test func unsupportedModeRetriesOnceAndUnusualFilesUseFullLookup() throws {
        try withLocks { root, first, second in
            for nonempty in [false, true] {
                if nonempty { try Data([1]).write(to: second) }
                var scans = 0
                let result = TaskStatusController.sessionOwnership(in: root) { tool, args, partial in
                    if tool == "/bin/ps" { return "7 ?? /bin/codex codex app-server\n" }
                    scans += 1
                    #expect(partial)
                    if args.contains("-X") { return "" }
                    return "p7\nn\(first.path)\n"
                }
                #expect(scans == (nonempty ? 1 : 2))
                #expect(result.owned == [first.deletingPathExtension().lastPathComponent])
                #expect(result.cli.isEmpty)
            }
        }
    }

    @Test func noOwnerDoesNotRunPSOrRepeatTheScan() throws {
        try withLocks { root, _, _ in
            var scans = 0
            let result = TaskStatusController.sessionOwnership(in: root) { tool, args, _ in
                scans += 1
                #expect(tool == "/usr/sbin/lsof" && args.contains("-V"))
                return "lsof: no file use located\n"
            }
            #expect(scans == 1)
            #expect(result.owned.isEmpty && result.cli.isEmpty)
        }
    }

    @Test func missingDirectoryAndUnavailableCommandsDoNotInventOwners() throws {
        try withLocks { root, first, _ in
            var calls = 0
            let missing = TaskStatusController.sessionOwnership(in: root.appendingPathComponent("missing")) { _, _, _ in
                calls += 1
                return nil
            }
            #expect(calls == 0 && missing.owned.isEmpty)
            for psOnly in [false, true] {
                calls = 0
                let result = TaskStatusController.sessionOwnership(in: root) { tool, _, _ in
                    calls += 1
                    if psOnly && tool == "/usr/sbin/lsof" { return "p7\nn\(first.path)\n" }
                    return nil
                }
                #expect(calls == 2)
                #expect(result.owned.isEmpty && result.cli.isEmpty)
            }
        }
    }

    @Test @MainActor func launchDateIsOnlyReadForRunningDesktopCandidates() {
        let now = Date()
        func thread(_ status: CodexDesktopThreadStatus) -> CodexDesktopThreadSnapshot {
            CodexDesktopThreadSnapshot(id: "one", title: "one", source: .user,
                                       startedAt: now, lastActiveAt: now, status: status)
        }
        let scheduled = TaskStatusSnapshot(id: "scheduled", startedAt: now, sessionUUID: nil,
                                           mode: nil, taskName: nil, isBackgroundTask: true,
                                           status: .running, exitCode: nil, lastMessage: nil)
        var lookups = 0
        var launch: Date? = now
        func check(_ threads: [CodexDesktopThreadSnapshot], tasks: [TaskStatusSnapshot] = [],
                   cli: [String: CodexCLIProcess] = [:]) -> Bool {
            TaskStatusController.hasRunningTasks(tasks: tasks, desktopThreads: threads, cliProcesses: cli) {
                lookups += 1
                return launch
            }
        }
        #expect(!check([]))
        #expect(!check([thread(.ended), thread(.unknown)]))
        #expect(!check([thread(.running)], cli: ["one": CodexCLIProcess(pid: 1, tty: "ttys000")]))
        #expect(check([thread(.running)], tasks: [scheduled]))
        #expect(lookups == 0)
        #expect(check([thread(.running)]))
        launch = now.addingTimeInterval(1)
        #expect(!check([thread(.running)]))
        launch = nil
        #expect(!check([thread(.running)]))
        #expect(lookups == 3)
    }
}

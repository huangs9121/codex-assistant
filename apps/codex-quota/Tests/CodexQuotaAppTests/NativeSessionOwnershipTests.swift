import Foundation
import Darwin
import CodexQuotaCore
import Testing
@testable import CodexQuotaApp

struct NativeSessionOwnershipTests {
    private func withLock(_ body: (URL, URL, String) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString
        let file = root.appendingPathComponent(id + ".lock")
        try Data().write(to: file)
        try body(root, file, id)
    }

    @Test func heldDescriptorsBypassLsofAndAreCheckedAgainEachPoll() throws {
        try withLock { root, lock, id in
            let first = try FileHandle(forReadingFrom: lock)
            let duplicate = try FileHandle(forReadingFrom: lock)
            let pid = getpid()
            var lsofCalls = 0
            var psCalls = 0
            func poll() -> (cli: [String: CodexCLIProcess], owned: Set<String>) {
                TaskStatusController.sessionOwnership(in: root, processes: [pid]) { tool, args, partial in
                    if tool == "/usr/sbin/lsof" {
                        lsofCalls += 1
                        return "lsof: no file use located\n"
                    }
                    psCalls += 1
                    #expect(tool == "/bin/ps" && !partial && args.last == String(pid))
                    return "\(pid) ttys009 /bin/codex codex\n"
                }
            }
            let initial = poll()
            #expect(initial.owned == [id])
            #expect(initial.cli[id] == CodexCLIProcess(pid: Int(pid), tty: "ttys009"))
            try first.close()
            #expect(poll().owned == [id])
            #expect(lsofCalls == 0 && psCalls == 2)
            try duplicate.close()
            #expect(poll().owned.isEmpty)
            #expect(lsofCalls == 1 && psCalls == 2)
        }
    }

    @Test func oneUnresolvedLockRequiresAFullFallback() throws {
        try withLock { root, lock, id in
            let held = try FileHandle(forReadingFrom: lock)
            defer { try? held.close() }
            let other = root.appendingPathComponent(UUID().uuidString + ".lock")
            try Data().write(to: other)
            var scans = 0
            let result = TaskStatusController.sessionOwnership(in: root, processes: [getpid()]) { tool, args, _ in
                if tool == "/bin/ps" { return "42 ttys007 /bin/codex codex\n" }
                scans += 1
                let names = Set(args.suffix(2).map { URL(fileURLWithPath: $0).lastPathComponent })
                #expect(names == [lock.lastPathComponent, other.lastPathComponent])
                return "p42\nn\(lock.path)\n"
            }
            #expect(scans == 1 && result.owned == [id] && result.cli[id]?.pid == 42)
        }
    }

    @Test func replacementAndIncompleteScansUseTheExistingFallback() throws {
        try withLock { root, lock, id in
            let held = try FileHandle(forReadingFrom: lock)
            defer { try? held.close() }
            try Data().write(to: lock, options: .atomic)
            for selection: ArraySlice<pid_t>? in [nil, [], [getpid()]] {
                var scans = 0
                let result = TaskStatusController.sessionOwnership(in: root, processes: selection) { tool, _, _ in
                    if tool == "/bin/ps" { return "33 ?? /bin/codex codex app-server\n" }
                    scans += 1
                    return "p33\nn\(lock.path)\n"
                }
                #expect(scans == 1 && result.owned == [id] && result.cli.isEmpty)
            }
        }
    }

    @Test func twoProcessesSharingALockKeepLsofSelectionOrder() throws {
        try withLock { root, lock, id in
            let held = try FileHandle(forReadingFrom: lock)
            defer { try? held.close() }
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sleep")
            child.arguments = ["10"]
            child.standardInput = held
            try child.run()
            defer {
                if child.isRunning { child.terminate() }
                child.waitUntilExit()
            }
            let pid = child.processIdentifier
            var scans = 0
            let result = TaskStatusController.sessionOwnership(in: root, processes: [getpid(), pid]) { tool, args, _ in
                if tool == "/bin/ps" {
                    #expect(args.last == String(pid))
                    return "\(pid) ttys010 /bin/codex codex\n"
                }
                scans += 1
                return "p\(getpid())\nn\(lock.path)\np\(pid)\nn\(lock.path)\n"
            }
            #expect(scans == 1 && result.owned == [id])
            #expect(result.cli[id]?.pid == Int(pid))
        }
    }

    @Test func onlyLiveOwnersWithoutAnyTerminalEvidenceCanSkipPS() {
        let pid = getpid()
        var owner = proc_bsdinfo()
        owner.pbi_pid = UInt32(pid)
        owner.pbi_uid = getuid()
        owner.e_tdev = UInt32.max
        owner.pbi_status = UInt32(SRUN)
        func eligible(_ info: proc_bsdinfo) -> Bool {
            TaskStatusController.isLiveWithoutTerminal(info, pid: pid)
        }
        #expect(eligible(owner))
        owner.pbi_status = UInt32(SSLEEP)
        #expect(eligible(owner))
        for flag in [PROC_FLAG_INEXIT, PROC_FLAG_CTTY, PROC_FLAG_CONTROLT] {
            var changed = owner
            changed.pbi_flags = UInt32(flag)
            #expect(!eligible(changed))
        }
        for state in [SZOMB, SSTOP, SIDL, 0] {
            var changed = owner
            changed.pbi_status = UInt32(state)
            #expect(!eligible(changed))
        }
        var changed = owner
        changed.e_tdev = 0
        #expect(!eligible(changed))
        changed = owner
        changed.e_tpgid = 1
        #expect(!eligible(changed))
        changed = owner
        changed.pbi_uid = getuid() ^ 1
        #expect(!eligible(changed))
        #expect(!TaskStatusController.isLiveWithoutTerminal(owner, pid: pid + 1))
    }

    @Test func realNonCLIHolderRetainsOwnershipWithoutACommandOverride() throws {
        try withLock { root, lock, id in
            let held = try FileHandle(forReadingFrom: lock)
            defer { try? held.close() }
            let result = TaskStatusController.sessionOwnership(in: root, processes: [getpid()])
            #expect(result.owned == [id] && result.cli.isEmpty)
        }
    }
}

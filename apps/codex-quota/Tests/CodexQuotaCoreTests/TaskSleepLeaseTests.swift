import CodexQuotaCore
import Foundation

enum TaskSleepLeaseTests {
    static let all: [TaskStatusParserTestCase] = [
        TaskStatusParserTestCase(name: "task sleep lease round trips strict numeric fields", run: roundTrip),
        TaskStatusParserTestCase(name: "task sleep lease rejects commands malformed fields and stale lifetimes", run: rejectsUnsafeInput),
        TaskStatusParserTestCase(name: "task sleep policy leaves the default system setting alone", run: defaultDoesNotWrite),
        TaskStatusParserTestCase(name: "task sleep policy takes over idle monitoring as ordinary sleep", run: idleLeaseRestoresOrdinarySleep),
        TaskStatusParserTestCase(name: "task sleep policy prevents sleep for any active lease", run: activeLeaseWins),
        TaskStatusParserTestCase(name: "task sleep policy restores after expiration or task end", run: journalRecovery),
        TaskStatusParserTestCase(name: "sleep helper acknowledges each renewal once while validating every poll", run: renewalWork),
        TaskStatusParserTestCase(name: "sleep helper rechecks after changes, missing receipts, journal loss or 30 seconds", run: recheck),
        TaskStatusParserTestCase(name: "sleep helper retries failed writes and restores on lease loss", run: retryAndRestore)
    ]

    private static func roundTrip() -> Bool {
        let lease = TaskSleepLease(uid: 502, ownerPID: 1234, scannedAt: 1_000, expiresAt: 1_060, hasRunningTasks: true, restoreSleepDisabled: false)
        return TaskSleepLease.decode(lease.encoded()) == lease && lease.isValid(at: 1_030)
    }

    private static func rejectsUnsafeInput() -> Bool {
        let command = Data("1\n502\n1234\n1000\n1060\n1\n0\n/bin/sh\n".utf8)
        let oversizedLifetime = TaskSleepLease(uid: 502, ownerPID: 1234, scannedAt: 1_000, expiresAt: 1_061, hasRunningTasks: false, restoreSleepDisabled: false)
        let invalidOwner = TaskSleepLease(uid: 0, ownerPID: 1, scannedAt: 1_000, expiresAt: 1_010, hasRunningTasks: false, restoreSleepDisabled: false)
        return TaskSleepLease.decode(command) == nil
            && TaskSleepLease.decode(Data("1\n502\n1234\n1000\n1060\n1\n1\n".utf8)) == nil
            && !oversizedLifetime.isValid(at: 1_030)
            && !invalidOwner.isValid(at: 1_005)
    }

    private static func defaultDoesNotWrite() -> Bool {
        TaskSleepLeasePolicy.decision(validLeases: [], hasJournal: false) == .noChange
    }

    private static func idleLeaseRestoresOrdinarySleep() -> Bool {
        TaskSleepLeasePolicy.decision(validLeases: [idleLease], hasJournal: false) == .setSleepDisabled(false)
    }

    private static func activeLeaseWins() -> Bool {
        let active = TaskSleepLease(uid: 503, ownerPID: 2234, scannedAt: 1_000, expiresAt: 1_060, hasRunningTasks: true, restoreSleepDisabled: false)
        return TaskSleepLeasePolicy.decision(validLeases: [active], hasJournal: true) == .setSleepDisabled(true)
            && TaskSleepLeasePolicy.decision(validLeases: [idleLease, active], hasJournal: true) == .setSleepDisabled(true)
    }

    private static func journalRecovery() -> Bool {
        let expired = TaskSleepLease(uid: 502, ownerPID: 1234, scannedAt: 1_000, expiresAt: 1_060, hasRunningTasks: true, restoreSleepDisabled: false)
        let deadOwner = TaskSleepLease(uid: 502, ownerPID: 9999, scannedAt: 1_000, expiresAt: 1_060, hasRunningTasks: true, restoreSleepDisabled: false)
        let filteredExpired = TaskSleepLeasePolicy.validatedLeases([expired], now: 1_061) { _ in true }
        let filteredDeadOwner = TaskSleepLeasePolicy.validatedLeases([deadOwner], now: 1_030) { $0.ownerPID != 9999 }
        return filteredExpired.isEmpty
            && filteredDeadOwner.isEmpty
            && TaskSleepLeasePolicy.decision(validLeases: filteredExpired, hasJournal: true) == .setSleepDisabled(false)
            && TaskSleepLeasePolicy.decision(validLeases: filteredDeadOwner, hasJournal: true) == .setSleepDisabled(false)
            && TaskSleepLeasePolicy.decision(validLeases: [idleLease], hasJournal: true) == .setSleepDisabled(false)
    }

    private static func activeLease(pid: Int32 = 2234, scannedAt: Int64 = 1_000) -> TaskSleepLease {
        TaskSleepLease(uid: 503, ownerPID: pid, scannedAt: scannedAt, expiresAt: scannedAt + 60,
                       hasRunningTasks: true, restoreSleepDisabled: false)
    }

    private static func renewalWork() -> Bool {
        var helper = TaskSleepLeaseReconciler()
        let start = ContinuousClock.now
        var acknowledgements: [Int64] = []
        var checks = 0
        for second in stride(from: 0, to: 60, by: 2) {
            let lease = activeLease(scannedAt: 1_000 + Int64(second / 15 * 15))
            helper.reconcile(validLeases: [lease], hasJournal: second > 0,
                             now: start.advanced(by: .seconds(second)), statusMatches: { candidate, active in
                checks += 1
                return candidate == lease && active
            }) { active in
                acknowledgements.append(active ? lease.scannedAt : 0)
            }
        }
        return acknowledgements == [1_000, 1_015, 1_030, 1_045] && checks == 26
    }

    private static func recheck() -> Bool {
        var helper = TaskSleepLeaseReconciler()
        let start = ContinuousClock.now
        let active = activeLease()
        let replacement = activeLease(pid: 3344)
        var applied: [Int] = []
        func poll(_ second: Int, _ leases: [TaskSleepLease], journal: Bool = true, missing: UInt32? = nil) {
            helper.reconcile(validLeases: leases, hasJournal: journal,
                             now: start.advanced(by: .seconds(second)),
                             statusMatches: { lease, _ in lease.uid != missing }) { enabled in
                applied.append(enabled ? second : -second)
            }
        }
        poll(0, [active, idleLease])
        poll(2, [idleLease, active])
        poll(4, [active, idleLease], missing: idleLease.uid)
        poll(6, [active, idleLease], journal: false)
        poll(8, [replacement, idleLease])
        poll(10, [replacement])
        poll(39, [replacement])
        poll(40, [replacement])
        poll(42, [idleLease])
        return applied == [0, 4, 6, 8, 10, 40, -42]
    }

    private static func retryAndRestore() -> Bool {
        enum Simulated: Error { case writeFailure }
        var helper = TaskSleepLeaseReconciler()
        let lease = activeLease()
        var applied: [Bool] = []
        func poll(_ leases: [TaskSleepLease], journal: Bool = true) {
            helper.reconcile(validLeases: leases, hasJournal: journal,
                             statusMatches: { _, _ in true }) { applied.append($0) }
        }
        poll([lease])
        do {
            try helper.reconcile(validLeases: [lease], hasJournal: true, statusMatches: { _, _ in false }) { _ in
                throw Simulated.writeFailure
            }
            return false
        } catch {}
        poll([lease])
        poll([])
        poll([], journal: false)
        poll([lease])
        poll([], journal: false)
        poll([lease])
        return applied == [true, true, false, true, true]
    }

    private static let idleLease = TaskSleepLease(uid: 502, ownerPID: 1234, scannedAt: 1_000, expiresAt: 1_060, hasRunningTasks: false, restoreSleepDisabled: false)
}

import CodexQuotaCore
import Foundation
import os

struct TaskStatusParserTestCase: Sendable {
    let name: String
    let run: @Sendable () -> Bool
}

enum TaskStatusParserTests {
    static let all: [TaskStatusParserTestCase] = [
        TaskStatusParserTestCase(
            name: "task sessions log parses paths and status mode",
            run: testSessionsLogParsing
        ),
        TaskStatusParserTestCase(
            name: "task events log extracts EXIT_CODE",
            run: testEventsExitCode
        ),
        TaskStatusParserTestCase(
            name: "task events log without EXIT_CODE stays unfinished",
            run: testEventsWithoutExitCode
        ),
        TaskStatusParserTestCase(
            name: "task run log extracts the final exit code",
            run: testRunLogExitCode
        ),
        TaskStatusParserTestCase(
            name: "task rollout filename restores UUID",
            run: testRolloutFilenameUUID
        ),
        TaskStatusParserTestCase(
            name: "task tmux name hashes workdir with newline",
            run: testTmuxSessionName
        ),
        TaskStatusParserTestCase(
            name: "task archive snapshot joins session and last message",
            run: testArchiveSnapshot
        ),
        TaskStatusParserTestCase(
            name: "task polls read exit codes once and skip unnecessary tmux and rollout lookups",
            run: testTaskPollWork
        ),
        TaskStatusParserTestCase(name: "task polls reuse stable archive inputs and discard changed files", run: testArchiveInputCache),
        TaskStatusParserTestCase(name: "task polls keep tmux and time live and retry unreadable tails", run: testArchiveCacheFreshness),
        TaskStatusParserTestCase(name: "task polls discard inputs modified while reading", run: testArchiveCacheWriteRace),
        TaskStatusParserTestCase(name: "task polls bound cached tails to the latest 50 archives", run: testArchiveTailBudget),
        TaskStatusParserTestCase(
            name: "task polls share a single rollout walk and tmux probe across unfinished archives",
            run: testSharedTaskLookups
        ),
        TaskStatusParserTestCase(
            name: "task sidecar name takes priority and cleans dashed date",
            run: testSidecarNameWithDashedDate
        ),
        TaskStatusParserTestCase(
            name: "task sidecar name cleans compact date and keeps Chinese",
            run: testSidecarNameWithCompactDateAndChinese
        ),
        TaskStatusParserTestCase(
            name: "task name falls back from sidecar to session then nil",
            run: testTaskNameFallbackChain
        ),
        TaskStatusParserTestCase(
            name: "task name falls back to run log user prompt heading",
            run: testRunLogNameFallback
        ),
        TaskStatusParserTestCase(
            name: "task unmatched status session does not create snapshot",
            run: testUnmatchedStatusEntryIsHidden
        ),
        TaskStatusParserTestCase(
            name: "task unfinished events require the matching tmux session",
            run: testRunningTmuxSession
        ),
        TaskStatusParserTestCase(
            name: "Codex desktop session meta parses main subagent and missing fields",
            run: testDesktopSessionMetaParsing
        ),
        TaskStatusParserTestCase(
            name: "Codex Desktop originator parses vscode threads and object subagent sources while filtering exec and review",
            run: testCurrentCodexDesktopSessionMetaParsing
        ),
        TaskStatusParserTestCase(
            name: "Codex desktop sessions filter originator classify freshness and cap rows",
            run: testDesktopSessionFilteringAndFreshness
        ),
        TaskStatusParserTestCase(
            name: "shared session history keeps cross-day CLI-created sessions",
            run: testCrossDayCLIHistory
        ),
        TaskStatusParserTestCase(name: "shared history treats creation sources equally and reconciles stale activity", run: testSharedHistoryOwnership),
        TaskStatusParserTestCase(name: "CLI processes require a real terminal owner and disappear after exit", run: testCLIProcessOwners),
        TaskStatusParserTestCase(name: "shared history cache observes changed lifecycle files", run: testSharedHistoryCache),
        TaskStatusParserTestCase(
            name: "Codex desktop scanner reads only today and yesterday directories",
            run: testDesktopSessionDirectoryScan
        ),
        TaskStatusParserTestCase(
            name: "Codex desktop scanner recovers old active files modified after client launch",
            run: testDesktopSessionSinceScan
        ),
        TaskStatusParserTestCase(
            name: "Codex desktop scanner follows explicit lifecycle events",
            run: testDesktopSessionLifecycleEvents
        ),
        TaskStatusParserTestCase(
            name: "Codex desktop scanner expands a verbose log through the latest lifecycle start",
            run: testDesktopSessionLargeLifecycleLog
        ),
        TaskStatusParserTestCase(
            name: "Codex desktop scanner incrementally follows complete EOF lifecycle turns",
            run: testDesktopSessionIncrementalLifecycle
        ),
        TaskStatusParserTestCase(
            name: "Codex desktop scanner waits for split UTF-8 and JSON lines",
            run: testDesktopSessionSplitLine
        ),
        TaskStatusParserTestCase(
            name: "Codex desktop scanner rebuilds after truncation and atomic replacement",
            run: testDesktopSessionFileReplacement
        ),
        TaskStatusParserTestCase(name: "Codex handles split markers and retracts invalid EOF", run: testLifecycleBlockBoundary),
        TaskStatusParserTestCase(name: "Codex preserves long lifecycle events across giant noise", run: testOversizedLifecycleAndNoise),
        TaskStatusParserTestCase(name: "Codex detects equal size and mtime rewrites", run: testSameLengthSameDateOverwrite),
        TaskStatusParserTestCase(
            name: "Codex desktop scanner keeps unchanged history in stable order",
            run: testDesktopSessionLargeHistoryCache
        ),
        TaskStatusParserTestCase(
            name: "task stale log without tmux is marked interrupted and clearable",
            run: testInterruptedZombieTask
        ),
        TaskStatusParserTestCase(
            name: "task stale run log without events is interrupted despite live tmux",
            run: testStaleRunLogInterruptedWithLiveTmux
        ),
        TaskStatusParserTestCase(
            name: "task orphan events recover nearest rollout UUID",
            run: testRolloutRecovery
        ),
        TaskStatusParserTestCase(
            name: "task completion notifications baseline and deduplicate",
            run: testCompletionDetection
        ),
        TaskStatusParserTestCase(
            name: "task notification state persists",
            run: testNotificationStatePersistence
        ),
        TaskStatusParserTestCase(
            name: "task snapshots merge by newest start time and limit archives",
            run: testSnapshotMerge
        ),
        TaskStatusParserTestCase(
            name: "task snapshots merge archives from multiple task directories",
            run: testMultiDirectorySnapshots
        ),
        TaskStatusParserTestCase(
            name: "task archive moves only completed records and parser skips archived",
            run: testArchiveCompletedRecords
        ),
        TaskStatusParserTestCase(
            name: "task archive moves one selected record and keeps peer records",
            run: testArchiveSingleRecord
        ),
        TaskStatusParserTestCase(
            name: "task orphan session removal preserves peer log lines and snapshots",
            run: testOrphanSessionRemoval
        ),
        TaskStatusParserTestCase(
            name: "task cleanup removes terminal orphan sessions",
            run: testTerminalOrphanCleanup
        )
    ]

    private static let shanghai = TimeZone(secondsFromGMT: 8 * 60 * 60)!
    private static let sessionUUID =
        "019fb5f6-40d1-7383-ac0d-48b797170e07"

    private static func testSessionsLogParsing() -> Bool {
        let contents = """
        2026-07-31 10:17:47 \(sessionUUID) sync /tmp/My Brief.md
        invalid line
        2026-07-31 10:18:00 019fb5f6-40d1-7383-ac0d-48b797170e08 status status
        """
        let entries = TaskStatusParser.sessionEntries(
            from: contents,
            timeZone: shanghai
        )
        return entries.count == 2
            && entries[0].sessionUUID == sessionUUID
            && entries[0].mode == .sync
            && entries[0].briefPath == "/tmp/My Brief.md"
            && entries[1].mode == .status
            && entries[1].briefPath == "status"
    }

    private static func testEventsExitCode() -> Bool {
        let contents = """
        {"type":"turn.started"}
        EXIT_CODE=7
        """
        return TaskStatusParser.exitCode(
            fromEventsContents: contents
        ) == 7
    }

    private static func testEventsWithoutExitCode() -> Bool {
        let contents = """
        {"type":"turn.started"}
        {"type":"item.completed","exit_code":0}
        """
        return TaskStatusParser.exitCode(
            fromEventsContents: contents
        ) == nil
    }

    private static func testRunLogExitCode() -> Bool {
        let contents = """
        exit code: 9
        more output
        exit code: -2
        """
        return TaskStatusParser.exitCode(
            fromRunLogContents: contents
        ) == -2
    }

    private static func testRolloutFilenameUUID() -> Bool {
        let filename =
            "rollout-2026-07-31T10-17-47-\(sessionUUID).jsonl"
        return TaskStatusParser.sessionUUID(
            fromRolloutFilename: filename
        ) == sessionUUID
            && TaskStatusParser.sessionUUID(
                fromRolloutFilename: "not-a-rollout.jsonl"
            ) == nil
    }

    private static func testTmuxSessionName() -> Bool {
        TaskStatusParser.tmuxSessionName(
            forWorkingDirectoryPath:
                "/Users/openclaw/Projects/codex助手"
        ) == "codex-task-cc6493e5"
    }

    private static func testArchiveSnapshot() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let stamp = "20260731-101747"
            guard
                write(
                    "2026-07-31 10:17:47 \(sessionUUID) sync /tmp/My Brief.md\n",
                    to: tasks.appendingPathComponent("sessions.log")
                ),
                write(
                    "{\"type\":\"turn.completed\"}\nEXIT_CODE=0\n",
                    to: tasks.appendingPathComponent(
                        "\(stamp)-events.jsonl"
                    )
                ),
                write(
                    "Finished successfully.",
                    to: tasks.appendingPathComponent(
                        "\(stamp)-last-message.md"
                    )
                )
            else {
                return false
            }
            let parser = TaskStatusParser(
                tasksDirectory: tasks,
                workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions,
                timeZone: shanghai,
                tmuxStatusProvider: { _ in false }
            )
            guard let task = parser.snapshots().first else {
                return false
            }
            return task.sessionUUID == sessionUUID
                && task.taskName == "My Brief"
                && task.status == .done
                && task.exitCode == 0
                && task.endedAt != nil
                && task.lastMessage == "Finished successfully."
        }
    }

    private static func testTaskPollWork() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let events = tasks.appendingPathComponent("20260731-101747-events.jsonl")
            let run = tasks.appendingPathComponent("20260731-101747-run.log")
            let eventEnd = date("2026-07-31 10:20:00")
            let runEnd = eventEnd.addingTimeInterval(60)
            let tmuxCalls = OSAllocatedUnfairLock(initialState: 0)
            let reads = OSAllocatedUnfairLock(initialState: [String: Int]())
            var parser = TaskStatusParser(
                tasksDirectory: tasks, workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions, timeZone: shanghai,
                tmuxStatusProvider: { _ in tmuxCalls.withLock { $0 += 1 }; return true }
            )
            let read = parser.readLogTail
            parser.readLogTail = { url in
                reads.withLock { $0[url.lastPathComponent, default: 0] += 1 }
                return read(url)
            }
            parser.enumerateRollouts = { _, _ in
                reads.withLock { $0["rollouts", default: 0] += 1 }
                return nil
            }
            guard write("2026-07-31 10:17:47 \(sessionUUID) status status\n",
                        to: tasks.appendingPathComponent("sessions.log")),
                  parser.snapshots().isEmpty,
                  write("started\n", to: events), setModificationDate(eventEnd, for: events),
                  write("exit code: 7\n", to: run), setModificationDate(runEnd, for: run),
                  let first = parser.snapshots().first, first.sessionUUID == sessionUUID,
                  first.status == .failed, first.exitCode == 7, first.endedAt == runEnd,
                  append("EXIT_CODE=0\n", to: events), setModificationDate(eventEnd, for: events),
                  let second = parser.snapshots().first, second.status == .done,
                  second.exitCode == 0, second.endedAt == eventEnd else { return false }
            return reads.withLock { $0 } == [events.lastPathComponent: 2, run.lastPathComponent: 1]
                && tmuxCalls.withLock { $0 } == 0
        }
    }

    private static func testArchiveInputCache() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let id = "20260731-101747"
            let events = tasks.appendingPathComponent("\(id)-events.jsonl")
            let run = tasks.appendingPathComponent("\(id)-run.log")
            let brief = tasks.appendingPathComponent("\(id)-events.brief")
            let message = tasks.appendingPathComponent("\(id)-last-message.md")
            let index = tasks.appendingPathComponent("sessions.log")
            let end = date("2026-07-31 10:20:00")
            var parser = makeParser(tasks: tasks, sessions: sessions)
            let reads = OSAllocatedUnfairLock(initialState: 0)
            let tail = parser.readLogTail
            parser.readLogTail = { url in
                reads.withLock { $0 += 1 }
                return tail(url)
            }
            guard write("2026-07-31 10:17:47 \(sessionUUID) status status\n", to: index),
                  write("started\n", to: events),
                  write("user\n# first\nexit code: 1\n", to: run), setModificationDate(end, for: run),
                  write("one", to: message), setModificationDate(end, for: message),
                  let first = parser.snapshots().first, first.exitCode == 1, first.taskName == "first",
                  first.sessionUUID == sessionUUID, first.lastMessage == "one",
                  parser.snapshots() == [first], reads.withLock({ $0 }) == 2 else { return false }

            // Rewrite in place, preserving inode, size and mtime.
            do {
                let handle = try FileHandle(forWritingTo: run)
                defer { try? handle.close() }
                try handle.write(contentsOf: Data("user\n# other\nexit code: 0\n".utf8))
            } catch { return false }
            guard setModificationDate(end, for: run),
                  replaceAtomically("two", at: message), setModificationDate(end, for: message),
                  let changed = parser.snapshots().first, changed.status == .done,
                  changed.taskName == "other", changed.lastMessage == "two", changed.endedAt == end,
                  reads.withLock({ $0 }) == 3,
                  replaceAtomically("user\n# third\nexit code: 2\n", at: run), setModificationDate(end, for: run),
                  write("/tmp/override.md", to: brief),
                  let replaced = parser.snapshots().first, replaced.exitCode == 2, replaced.taskName == "override",
                  reads.withLock({ $0 }) == 4,
                  append("EXIT_CODE=0\n", to: events),
                  write("/tmp/updated.md", to: brief),
                  replaceAtomically("2026-07-31 10:17:47 \(sessionUUID) resume /tmp/fallback.md\n", at: index),
                  let finished = parser.snapshots().first else { return false }
            return finished.status == .done && finished.mode == .resume && finished.taskName == "updated"
                && reads.withLock { $0 } == 5
        }
    }

    private static func testArchiveCacheFreshness() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let events = tasks.appendingPathComponent("20260731-101747-events.jsonl")
            let end = date("2026-07-31 10:20:00")
            let probes = OSAllocatedUnfairLock(initialState: 0)
            let reads = OSAllocatedUnfairLock(initialState: 0)
            var parser = TaskStatusParser(
                tasksDirectory: tasks, workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions, timeZone: shanghai,
                tmuxStatusProvider: { _ in probes.withLock { $0 += 1; return $0 == 1 } }
            )
            let tail = parser.readLogTail
            parser.readLogTail = { url in
                let attempt = reads.withLock { $0 += 1; return $0 }
                return attempt == 1 ? nil : tail(url)
            }
            guard write("started\n", to: events), setModificationDate(end, for: events),
                  parser.snapshots(now: end).first?.status == .running,
                  parser.snapshots(now: end).first?.status == .failed,
                  parser.snapshots(now: end.addingTimeInterval(600)).first?.status == .failed,
                  let stale = parser.snapshots(now: end.addingTimeInterval(601)).first,
                  stale.status == .interrupted, stale.endedAt == end,
                  probes.withLock({ $0 }) == 4, reads.withLock({ $0 }) == 2 else { return false }
            return append("EXIT_CODE=0\n", to: events) && parser.snapshots().first?.status == .done
                && probes.withLock { $0 } == 4 && reads.withLock { $0 } == 3
        }
    }

    private static func testArchiveCacheWriteRace() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let events = tasks.appendingPathComponent("20260731-101747-events.jsonl")
            guard write("EXIT_CODE=1\n", to: events) else { return false }
            let reads = OSAllocatedUnfairLock(initialState: 0)
            var parser = makeParser(tasks: tasks, sessions: sessions)
            let tail = parser.readLogTail
            parser.readLogTail = { url in
                let result = tail(url)
                if reads.withLock({ $0 += 1; return $0 == 1 }) {
                    guard replaceAtomically("EXIT_CODE=0\n", at: url) else { return nil }
                }
                return result
            }
            return parser.snapshots().first?.status == .failed
                && parser.snapshots().first?.status == .done
                && parser.snapshots().first?.status == .done
                && reads.withLock { $0 } == 2
        }
    }

    private static func testArchiveTailBudget() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let reads = OSAllocatedUnfairLock(initialState: 0)
            var parser = makeParser(tasks: tasks, sessions: sessions)
            let tail = parser.readLogTail
            parser.readLogTail = { url in
                reads.withLock { $0 += 1 }
                return tail(url)
            }
            func run(_ index: Int) -> URL {
                tasks.appendingPathComponent(String(format: "20260731-1017%02d-run.log", index))
            }
            for index in 0..<50 {
                guard write("user\nsample\nexit code: 0\n", to: run(index)) else { return false }
            }
            let first = parser.snapshots()
            guard first.count == 50, first.last?.id == "20260731-101700",
                  first.allSatisfy({ $0.status == .done && $0.taskName == "sample" }),
                  parser.snapshots() == first, reads.withLock({ $0 }) == 50,
                  write("user\nnew\nexit code: 0\n", to: run(50)),
                  parser.snapshots().last?.id == "20260731-101701", reads.withLock({ $0 }) == 51,
                  (try? FileManager.default.removeItem(at: run(50))) != nil else { return false }
            // The unchanged file at index 0 fell out of the previous poll and must be read again.
            return parser.snapshots() == first && reads.withLock { $0 } == 52
        }
    }

    private static func testSharedTaskLookups() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let now = date("2026-07-31 12:00:00")
            let tmuxCalls = OSAllocatedUnfairLock(initialState: 0)
            let walks = OSAllocatedUnfairLock(initialState: 0)
            var parser = TaskStatusParser(
                tasksDirectory: tasks, workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions, timeZone: shanghai,
                tmuxStatusProvider: { _ in tmuxCalls.withLock { $0 += 1 }; return true }
            )
            let enumerate = parser.enumerateRollouts
            parser.enumerateRollouts = { root, keys in
                walks.withLock { $0 += 1 }
                return enumerate(root, keys)
            }
            let ids = [sessionUUID, "019fb5f6-40d1-7383-ac0d-48b797170e08"]
            for (index, hour) in ["12", "11"].enumerated() {
                let events = tasks.appendingPathComponent("20260731-\(hour)0000-events.jsonl")
                let rollout = sessions.appendingPathComponent(
                    "rollout-2026-07-31T\(hour)-00-00-\(ids[index]).jsonl"
                )
                let modified = now.addingTimeInterval(-3600 * Double(index))
                guard write("started\n", to: events), setModificationDate(modified, for: events),
                      write("{}\n", to: rollout), setModificationDate(modified, for: rollout)
                else { return false }
            }
            let tasks = parser.snapshots(now: now)
            return tasks.compactMap(\.sessionUUID) == ids && tasks.map(\.status) == [.running, .failed]
                && walks.withLock { $0 } == 1 && tmuxCalls.withLock { $0 } == 1
        }
    }

    private static func testSidecarNameWithDashedDate() -> Bool {
        sidecarTaskName(
            briefPath: "/tmp/2026-08-01-popover-panel.md",
            expected: "popover-panel"
        )
    }

    private static func testSidecarNameWithCompactDateAndChinese() -> Bool {
        sidecarTaskName(
            briefPath: "/tmp/20260731-菜单栏任务监控.md",
            expected: "菜单栏任务监控"
        )
    }

    private static func testTaskNameFallbackChain() -> Bool {
        let fallbackWorked = withTemporaryDirectories { tasks, sessions in
            let stamp = "20260731-101747"
            guard
                write(
                    "2026-07-31 10:17:47 \(sessionUUID) sync /tmp/2026-08-01-session-fallback.md\n",
                    to: tasks.appendingPathComponent("sessions.log")
                ),
                write(
                    "EXIT_CODE=0\n",
                    to: tasks.appendingPathComponent("\(stamp)-events.jsonl")
                )
            else {
                return false
            }
            return makeParser(tasks: tasks, sessions: sessions)
                .snapshots().first?.taskName == "session-fallback"
        }
        let nilFallbackWorked = withTemporaryDirectories { tasks, sessions in
            guard write(
                "EXIT_CODE=0\n",
                to: tasks.appendingPathComponent(
                    "20260731-101747-events.jsonl"
                )
            ) else {
                return false
            }
            return makeParser(tasks: tasks, sessions: sessions)
                .snapshots().first?.taskName == nil
        }
        return fallbackWorked && nilFallbackWorked
    }

    private static func testRunLogNameFallback() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let runLog = """
            续派会话: 01a03d51-9e15-7981-9024-3df564a469ab
            codex: /usr/local/bin/codex | workdir: /tmp/work
            --------
            user
            # 续派：右键快捷操作 —— 选定方案 1

            按原简报继续完成全部实现。
            warning: resumed with another model
            codex
            exit code: 0
            """
            guard write(
                runLog,
                to: tasks.appendingPathComponent(
                    "20260731-101747-run.log"
                )
            ) else {
                return false
            }
            return makeParser(tasks: tasks, sessions: sessions)
                .snapshots().first?.taskName
                == "右键快捷操作 —— 选定方案 1"
        }
    }

    private static func testUnmatchedStatusEntryIsHidden() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            guard write(
                "2026-07-31 10:18:00 \(sessionUUID) status status\n",
                to: tasks.appendingPathComponent("sessions.log")
            ) else {
                return false
            }
            let parser = TaskStatusParser(
                tasksDirectory: tasks,
                workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions,
                timeZone: shanghai,
                tmuxStatusProvider: { _ in true }
            )
            return parser.snapshots().isEmpty
        }
    }

    private static func sidecarTaskName(
        briefPath: String,
        expected: String
    ) -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let stamp = "20260731-101747"
            guard
                write(
                    "2026-07-31 10:17:47 \(sessionUUID) sync /tmp/wrong-name.md\n",
                    to: tasks.appendingPathComponent("sessions.log")
                ),
                write(
                    "EXIT_CODE=0\n",
                    to: tasks.appendingPathComponent("\(stamp)-events.jsonl")
                ),
                write(
                    "\(briefPath)\n",
                    to: tasks.appendingPathComponent("\(stamp)-events.brief")
                )
            else {
                return false
            }
            return makeParser(tasks: tasks, sessions: sessions)
                .snapshots().first?.taskName == expected
        }
    }

    private static func makeParser(
        tasks: URL,
        sessions: URL
    ) -> TaskStatusParser {
        TaskStatusParser(
            tasksDirectory: tasks,
            workingDirectory: tasks.deletingLastPathComponent(),
            codexSessionsDirectory: sessions,
            timeZone: shanghai,
            tmuxStatusProvider: { _ in false }
        )
    }

    private static func testRolloutRecovery() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let stamp = "20260731-113832"
            let events = tasks.appendingPathComponent(
                "\(stamp)-events.jsonl"
            )
            let rolloutDirectory = sessions.appendingPathComponent(
                "2026/07/31",
                isDirectory: true
            )
            let rollout = rolloutDirectory.appendingPathComponent(
                "rollout-2026-07-31T11-38-32-\(sessionUUID).jsonl"
            )
            guard
                (try? FileManager.default.createDirectory(
                    at: rolloutDirectory,
                    withIntermediateDirectories: true
                )) != nil,
                write("EXIT_CODE=0\n", to: events),
                write("{}\n", to: rollout)
            else {
                return false
            }
            let modificationDate = date(
                "2026-07-31 11:39:00"
            )
            guard
                setModificationDate(modificationDate, for: events),
                setModificationDate(
                    modificationDate.addingTimeInterval(30),
                    for: rollout
                )
            else {
                return false
            }
            let parser = TaskStatusParser(
                tasksDirectory: tasks,
                workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions,
                timeZone: shanghai,
                tmuxStatusProvider: { _ in false }
            )
            return parser.snapshots().first?.sessionUUID == sessionUUID
        }
    }

    private static func testRunningTmuxSession() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            guard write(
                "{\"type\":\"turn.started\"}\n",
                to: tasks.appendingPathComponent(
                    "20260731-113832-events.jsonl"
                )
            ) else {
                return false
            }
            let expectedName = TaskStatusParser.tmuxSessionName(
                forWorkingDirectoryPath:
                    tasks.deletingLastPathComponent().path
            )
            let parser = TaskStatusParser(
                tasksDirectory: tasks,
                workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions,
                timeZone: shanghai,
                tmuxStatusProvider: { $0 == expectedName }
            )
            return parser.snapshots().first?.status == .running
        }
    }

    private static func testDesktopSessionMetaParsing() -> Bool {
        let now = date("2026-07-31 10:30:00")
        let mainID = sessionUUID
        let subagentID = "019fb5f6-40d1-7383-ac0d-48b797170e08"
        let fallbackID = "019fb5f6-40d1-7383-ac0d-48b797170e09"
        let cliID = "019fb5f6-40d1-7383-ac0d-48b797170e10"
        let main = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"codex_work_desktop","thread_source":"user","id":"\(mainID)","cwd":"/Users/openclaw/Projects/MXDT"}}
            """,
            fileURL: rolloutURL(id: mainID),
            modificationDate: now.addingTimeInterval(-60),
            now: now,
            timeZone: shanghai
        )
        let subagent = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"codex_work_desktop","thread_source":"subagent","id":"\(subagentID)","parent_thread_id":"\(mainID)","cwd":"/Users/openclaw/Projects/codex助手","agent_nickname":"Averroes","agent_path":"/root/prd_copy_flow_audit"}}
            """,
            fileURL: rolloutURL(id: subagentID),
            modificationDate: now.addingTimeInterval(-60),
            now: now,
            timeZone: shanghai
        )
        let missingFields = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"codex_work_desktop","id":"\(fallbackID)"}}
            """,
            fileURL: rolloutURL(id: fallbackID),
            modificationDate: now.addingTimeInterval(-60),
            now: now,
            timeZone: shanghai
        )
        let cli = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"codex-tui","source":"cli","id":"\(cliID)","cwd":"/Users/openclaw/Projects/CLI"}}
            """,
            fileURL: rolloutURL(id: cliID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )
        return main?.title == "MXDT"
            && main?.source == .user
            && main?.startedAt == date("2026-07-31 10:00:00")
            && subagent?.title == "Averroes · prd_copy_flow_audit"
            && subagent?.source == .subagent
            && subagent?.parentThreadID == mainID
            && missingFields?.title == "Codex"
            && missingFields?.source == .user
            && cli?.createdByCLI == true
            && cli?.title == "CLI"
    }

    private static func testCurrentCodexDesktopSessionMetaParsing() -> Bool {
        let now = date("2026-12-23 17:05:00")
        let mainID = "00000000-0000-4000-8000-000000000001"
        let agentCreatedID = "00000000-0000-4000-8000-000000000002"
        let spawnedID = "00000000-0000-4000-8000-000000000003"
        let nestedOnlyID = "00000000-0000-4000-8000-000000000004"
        let execID = "00000000-0000-4000-8000-000000000005"
        let reviewID = "00000000-0000-4000-8000-000000000006"
        let guardianID = "00000000-0000-4000-8000-000000000007"
        let orcaID = "00000000-0000-4000-8000-000000000008"

        let desktopUser = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"Codex Desktop","source":"vscode","thread_source":"user","id":"\(mainID)","cwd":"/Users/example/Projects/SampleProject"}}
            """,
            fileURL: rolloutURL(id: mainID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )
        let agentCreated = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"Codex Desktop","source":"vscode","thread_source":"agent_created_thread","id":"\(agentCreatedID)","cwd":"/Users/example/Projects/SampleProject"}}
            """,
            fileURL: rolloutURL(id: agentCreatedID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )
        let spawnedSubagent = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"Codex Desktop","source":{"subagent":{"thread_spawn":{"parent_thread_id":"\(mainID)","depth":1,"agent_path":"/root/ui","agent_nickname":"Mencius","agent_role":null}}},"thread_source":"subagent","id":"\(spawnedID)","parent_thread_id":"\(mainID)","agent_nickname":"Mencius","agent_path":"/root/ui","cwd":"/Users/example/Projects/SampleProject"}}
            """,
            fileURL: rolloutURL(id: spawnedID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )
        let nestedOnlySubagent = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"Codex Desktop","source":{"subagent":{"thread_spawn":{"parent_thread_id":"\(mainID)","depth":1,"agent_path":"/root/docs","agent_nickname":"Parfit"}}},"id":"\(nestedOnlyID)","cwd":"/Users/example/Projects/SampleProject"}}
            """,
            fileURL: rolloutURL(id: nestedOnlyID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )
        let execSession = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"Codex Desktop","source":"exec","thread_source":"user","id":"\(execID)","cwd":"/Users/example/Projects/Example"}}
            """,
            fileURL: rolloutURL(id: execID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )
        let reviewSubagent = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"Codex Desktop","source":{"subagent":"review"},"thread_source":"subagent","id":"\(reviewID)","parent_thread_id":"\(execID)","cwd":"/Users/example/Projects/Example"}}
            """,
            fileURL: rolloutURL(id: reviewID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )
        let guardianSubagent = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"Codex Desktop","source":{"subagent":{"other":"guardian"}},"thread_source":"guardian_review","id":"\(guardianID)","cwd":"/Users/example/Projects/Example"}}
            """,
            fileURL: rolloutURL(id: guardianID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )
        let orcaSession = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: """
            {"type":"session_meta","payload":{"originator":"orca_desktop","source":"vscode","thread_source":"user","id":"\(orcaID)","cwd":"/Users/example/.orca/bots/bot"}}
            """,
            fileURL: rolloutURL(id: orcaID),
            modificationDate: now,
            now: now,
            timeZone: shanghai
        )

        return desktopUser?.title == "SampleProject"
            && desktopUser?.source == .user
            && desktopUser?.createdByCLI == false
            && agentCreated?.title == "SampleProject"
            && agentCreated?.source == .user
            && spawnedSubagent?.source == .subagent
            && spawnedSubagent?.parentThreadID == mainID
            && spawnedSubagent?.title == "Mencius · ui"
            && nestedOnlySubagent?.source == .subagent
            && nestedOnlySubagent?.parentThreadID == mainID
            && nestedOnlySubagent?.title == "Parfit · docs"
            && execSession == nil
            && reviewSubagent == nil
            && guardianSubagent == nil
            && orcaSession == nil
    }

    private static func testDesktopSessionFilteringAndFreshness() -> Bool {
        let now = date("2026-07-31 10:30:00")
        let runningID = sessionUUID
        let endedID = "019fb5f6-40d1-7383-ac0d-48b797170e08"
        let cliID = "019fb5f6-40d1-7383-ac0d-48b797170e09"
        let running = CodexDesktopThreadSnapshot(
            id: runningID,
            title: "Codex",
            source: .user,
            startedAt: now.addingTimeInterval(-119),
            lastActiveAt: now.addingTimeInterval(-119),
            status: .running
        )
        let ended = CodexDesktopThreadSnapshot(
            id: endedID,
            title: "Codex",
            source: .user,
            startedAt: now.addingTimeInterval(-120),
            lastActiveAt: now.addingTimeInterval(-120),
            status: .ended
        )
        let cliSession = CodexDesktopSessionScanner.snapshot(
            fromSessionMetaLine: desktopSessionMeta(
                id: cliID,
                originator: "codex_exec"
            ),
            fileURL: rolloutURL(id: cliID),
            modificationDate: now.addingTimeInterval(-30),
            now: now,
            timeZone: shanghai
        )
        guard cliSession == nil else {
            return false
        }

        let previousDay = CodexDesktopThreadSnapshot(
            id: "previous-day",
            title: "Yesterday",
            source: .user,
            startedAt: now.addingTimeInterval(-86_400),
            lastActiveAt: now.addingTimeInterval(-86_400),
            status: .ended
        )
        let additional = (0..<8).map { index in
            CodexDesktopThreadSnapshot(
                id: "recent-\(index)",
                title: "Recent \(index)",
                source: .user,
                startedAt: now.addingTimeInterval(-Double(index + 1)),
                lastActiveAt: now.addingTimeInterval(-Double(index + 1)),
                status: .ended
            )
        }
        let visible = CodexDesktopSessionScanner.visibleSnapshots(
            [running, ended, previousDay] + additional,
            now: now,
            timeZone: shanghai
        )
        return running.status == .running
            && ended.status == .ended
            && visible.count == CodexDesktopSessionScanner.displayLimit
            && visible.first?.id == runningID
            && !visible.contains(where: { $0.id == "previous-day" })
    }

    private static func testSharedHistoryCache() -> Bool {
        withTemporaryDirectories { _, sessions in
            let now = date("2026-07-31 10:30:00")
            let file = sessions.appendingPathComponent(rolloutURL(id: sessionUUID).lastPathComponent)
            let meta = desktopSessionMeta(id: sessionUUID, originator: "codex_work_desktop")
            let started = "{\"timestamp\":\"2026-07-31T02:00:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"cache-test\"}}"
            let ended = "{\"timestamp\":\"2026-07-31T02:05:00Z\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"cache-test\"}}"
            guard write(meta + "\n" + started + "\n", to: file), setModificationDate(now, for: file) else { return false }
            let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions)
            guard scanner.candidateSnapshots(since: .distantPast).first?.status == .running else { return false }
            guard write(meta + "\n" + started + "\n" + ended + "\n", to: file), setModificationDate(now.addingTimeInterval(1), for: file) else { return false }
            return scanner.candidateSnapshots(since: .distantPast).first?.status == .ended
        }
    }

    private static func testSharedHistoryOwnership() -> Bool {
        let now = date("2026-07-31 10:30:00")
        let old = now.addingTimeInterval(-3 * 86_400)
        let desktop = CodexDesktopThreadSnapshot(id: "desktop", title: "Desktop", source: .user, startedAt: old, lastActiveAt: old, status: .ended)
        let cli = CodexDesktopThreadSnapshot(id: "cli", title: "CLI", source: .user, startedAt: old, lastActiveAt: old, status: .running, createdByCLI: true)
        let released = cli.reconcilingOwner(isOwned: false)
        let history = [desktop, released]
        return released.status == .unknown && released.createdByCLI
            && cli.reconcilingOwner(isOwned: true).status == .running
            && Set(CodexDesktopSessionScanner.visibleSnapshots(history, now: now).map(\.id)) == ["desktop", "cli"]
            && Set(CodexDesktopThreadTree.groups(candidates: history, now: now).map(\.id)) == ["desktop", "cli"]
            && !TaskSleepActivity.hasRunningTasks(cliTasks: [], desktopThreads: history, codexDesktopLaunchDate: old.addingTimeInterval(-1))
    }

    private static func testCLIProcessOwners() -> Bool {
        let processList = """
          100 ttys001 /opt/homebrew/bin/codex codex resume sample
          200 ?? /Applications/ChatGPT.app/Contents/Resources/codex codex app-server
          300 ttys002 /usr/bin/python3 python3 codex-helper.py
          400 ?? /opt/homebrew/bin/codex codex exec sample
        """
        let owners = ["desktop-created-cli-owned": 100, "cli-created-desktop-owned": 200, "other": 300, "exec": 400, "exited": 500]
        let active = CodexCLIProcess.sessions(owners: owners, processList: processList)
        return active == ["desktop-created-cli-owned": CodexCLIProcess(pid: 100, tty: "ttys001")]
            && CodexCLIProcess.sessions(owners: owners, processList: "").isEmpty
            && CodexCLIProcess.sessions(owners: [:], processList: processList).isEmpty
    }

    private static func testCrossDayCLIHistory() -> Bool {
        let now = date("2026-07-31 10:30:00")
        let cli = CodexDesktopThreadSnapshot(
            id: sessionUUID,
            title: "CLI history",
            source: .user,
            startedAt: now.addingTimeInterval(-86_400),
            lastActiveAt: now.addingTimeInterval(-86_400),
            status: .ended,
            createdByCLI: true
        )
        return CodexDesktopSessionScanner.visibleSnapshots([cli], now: now).map(\.id) == [sessionUUID]
    }

    private static func testDesktopSessionDirectoryScan() -> Bool {
        withTemporaryDirectories { _, sessions in
            let now = date("2026-07-31 10:30:00")
            let directories = CodexDesktopSessionScanner.sessionDirectories(
                in: sessions,
                now: now,
                timeZone: shanghai
            )
            guard directories.count == 2 else {
                return false
            }
            let oldDirectory = sessions.appendingPathComponent(
                "2026/07/29",
                isDirectory: true
            )
            do {
                try directories.forEach {
                    try FileManager.default.createDirectory(
                        at: $0,
                        withIntermediateDirectories: true
                    )
                }
                try FileManager.default.createDirectory(
                    at: oldDirectory,
                    withIntermediateDirectories: true
                )
            } catch {
                return false
            }

            let todayID = sessionUUID
            let yesterdayID = "019fb5f6-40d1-7383-ac0d-48b797170e08"
            let oldID = "019fb5f6-40d1-7383-ac0d-48b797170e09"
            let todayURL = directories[0].appendingPathComponent(
                rolloutURL(id: todayID).lastPathComponent
            )
            let yesterdayURL = directories[1].appendingPathComponent(
                rolloutURL(id: yesterdayID).lastPathComponent
            )
            let oldURL = oldDirectory.appendingPathComponent(
                rolloutURL(id: oldID).lastPathComponent
            )
            guard
                write(
                    desktopSessionMeta(
                        id: todayID,
                        originator: "codex_work_desktop"
                    ) + "\nignored payload",
                    to: todayURL
                ),
                write(
                    desktopSessionMeta(
                        id: yesterdayID,
                        originator: "codex_work_desktop"
                    ),
                    to: yesterdayURL
                ),
                write(
                    desktopSessionMeta(
                        id: oldID,
                        originator: "codex_work_desktop"
                    ),
                    to: oldURL
                ),
                setModificationDate(now.addingTimeInterval(-30), for: todayURL),
                setModificationDate(now.addingTimeInterval(-60), for: yesterdayURL),
                setModificationDate(now.addingTimeInterval(-30), for: oldURL)
            else {
                return false
            }

            let snapshots = CodexDesktopSessionScanner(
                sessionsDirectory: sessions,
                timeZone: shanghai
            ).snapshots(now: now)
            return snapshots.map(\.id) == [todayID, yesterdayID]
        }
    }

    private static func testDesktopSessionLifecycleEvents() -> Bool {
        withTemporaryDirectories { _, sessions in
            let now = date("2026-07-31 10:30:00")
            let directory = CodexDesktopSessionScanner.sessionDirectories(
                in: sessions,
                now: now,
                timeZone: shanghai
            )[0]
            try? FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )

            let endedID = "019fb5f6-40d1-7383-ac0d-48b797170e08"
            let runningID = "019fb5f6-40d1-7383-ac0d-48b797170e09"
            let unknownID = "019fb5f6-40d1-7383-ac0d-48b797170e10"
            let endedURL = directory.appendingPathComponent(
                rolloutURL(id: endedID).lastPathComponent
            )
            let runningURL = directory.appendingPathComponent(
                rolloutURL(id: runningID).lastPathComponent
            )
            let unknownURL = directory.appendingPathComponent(
                rolloutURL(id: unknownID).lastPathComponent
            )
            let meta = { (id: String) in desktopSessionMeta(id: id, originator: "codex_work_desktop") }
            let endedEvents = """
            {"timestamp":"2026-07-31T02:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-ended"}}
            {"timestamp":"2026-07-31T02:05:00.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-ended"}}
            """
            let runningEvents = """
            {"timestamp":"2026-07-31T02:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-old"}}
            {"timestamp":"2026-07-31T02:05:00.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-old"}}
            {"timestamp":"2026-07-31T02:20:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-new"}}
            {"timestamp":"2026-07-31T02:21:00.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-old"}}
            """
            guard
                write(meta(endedID) + "\n" + endedEvents, to: endedURL),
                write(meta(runningID) + "\n" + runningEvents, to: runningURL),
                write(meta(unknownID) + "\n", to: unknownURL),
                setModificationDate(now.addingTimeInterval(-10), for: endedURL),
                setModificationDate(now.addingTimeInterval(-10), for: runningURL),
                setModificationDate(now.addingTimeInterval(-10), for: unknownURL)
            else {
                return false
            }

            let snapshots = CodexDesktopSessionScanner(
                sessionsDirectory: sessions,
                timeZone: shanghai
            ).snapshots(now: now)
            guard
                let ended = snapshots.first(where: { $0.id == endedID }),
                let running = snapshots.first(where: { $0.id == runningID }),
                let unknown = snapshots.first(where: { $0.id == unknownID })
            else {
                return false
            }
            return ended.status == .ended
                && ended.lastActiveAt == date("2026-07-31 10:05:00")
                && running.status == .running
                && running.startedAt == date("2026-07-31 10:20:00")
                && unknown.status == .unknown
                && unknown.lastActiveAt == now.addingTimeInterval(-10)
        }
    }

    private static func testDesktopSessionSinceScan() -> Bool {
        withTemporaryDirectories { _, sessions in
            let now = date("2026-07-31 10:30:00")
            let since = now.addingTimeInterval(-60)
            let oldDirectory = sessions.appendingPathComponent(
                "2026/07/28",
                isDirectory: true
            )
            let activeID = "019fb5f6-40d1-7383-ac0d-48b797170e11"
            let staleID = "019fb5f6-40d1-7383-ac0d-48b797170e12"
            let activeURL = oldDirectory.appendingPathComponent(
                rolloutURL(id: activeID).lastPathComponent
            )
            let staleURL = oldDirectory.appendingPathComponent(
                rolloutURL(id: staleID).lastPathComponent
            )
            try? FileManager.default.createDirectory(
                at: oldDirectory,
                withIntermediateDirectories: true
            )
            guard
                write(
                    desktopSessionMeta(id: activeID, originator: "codex_work_desktop")
                        + "\n{\"timestamp\":\"2026-07-31T02:20:00.000Z\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"active\"}}",
                    to: activeURL
                ),
                write(
                    desktopSessionMeta(id: staleID, originator: "codex_work_desktop"),
                    to: staleURL
                ),
                setModificationDate(now.addingTimeInterval(-30), for: activeURL),
                setModificationDate(now.addingTimeInterval(-61), for: staleURL)
            else {
                return false
            }

            let scanner = CodexDesktopSessionScanner(
                sessionsDirectory: sessions,
                timeZone: shanghai
            )
            let defaultIDs = scanner.candidateSnapshots(now: now).map(\.id)
            let recovered = scanner.candidateSnapshots(now: now, since: since)
            return defaultIDs.isEmpty
                && recovered.map(\.id) == [activeID]
                && recovered.first?.status == .running
        }
    }

    private static func testDesktopSessionLargeLifecycleLog() -> Bool {
        withTemporaryDirectories { _, sessions in
            let now = date("2026-07-31 10:30:00")
            let directory = CodexDesktopSessionScanner.sessionDirectories(
                in: sessions,
                now: now,
                timeZone: shanghai
            )[0]
            let runningID = "019fb5f6-40d1-7383-ac0d-48b797170e13"
            let endedID = "019fb5f6-40d1-7383-ac0d-48b797170e14"
            let noise = String(repeating: "x", count: 600_000)
            let lifecycle = "{\"timestamp\":\"2026-07-31T02:20:00.000Z\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"large\"}}"
            let completed = "{\"timestamp\":\"2026-07-31T02:25:00.000Z\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"large\"}}"
            let runningURL = directory.appendingPathComponent(rolloutURL(id: runningID).lastPathComponent)
            let endedURL = directory.appendingPathComponent(rolloutURL(id: endedID).lastPathComponent)
            try? FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            guard
                write(
                    desktopSessionMeta(id: runningID, originator: "codex_work_desktop")
                        + "\n" + lifecycle + "\n" + noise,
                    to: runningURL
                ),
                write(
                    desktopSessionMeta(id: endedID, originator: "codex_work_desktop")
                        + "\n" + lifecycle + "\n" + noise + "\n" + completed,
                    to: endedURL
                ),
                setModificationDate(now.addingTimeInterval(-10), for: runningURL),
                setModificationDate(now.addingTimeInterval(-10), for: endedURL)
            else {
                return false
            }
            let snapshots = CodexDesktopSessionScanner(
                sessionsDirectory: sessions,
                timeZone: shanghai
            ).candidateSnapshots(now: now)
            return snapshots.first(where: { $0.id == runningID })?.status == .running
                && snapshots.first(where: { $0.id == endedID })?.status == .ended
        }
    }

    private static func testDesktopSessionIncrementalLifecycle() -> Bool {
        withTemporaryDirectories { _, sessions in
            let now = date("2026-07-31 10:30:00")
            let modified = now.addingTimeInterval(-20)
            let id = sessionUUID
            let file = sessions.appendingPathComponent(rolloutURL(id: id).lastPathComponent)
            let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions, timeZone: shanghai)
            let start = "{\"timestamp\":\"2026-07-31T02:00:00Z\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"first\"}}"
            let complete = "{\"timestamp\":\"2026-07-31T02:05:00Z\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"first\"}}"
            let resumed = "{\"timestamp\":\"2026-07-31T02:20:00Z\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"second\"}}"
            let oldComplete = "{\"timestamp\":\"2026-07-31T02:21:00Z\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"first\"}}"
            let abort = "{\"timestamp\":\"2026-07-31T02:25:00Z\",\"payload\":{\"type\":\"turn_aborted\",\"turn_id\":\"second\"}}"
            let thirdStart = "{\"payload\":{\"type\":\"task_started\",\"turn_id\":\"third\",\"started_at\":\(date("2026-07-31 10:27:00").timeIntervalSince1970)}}"
            let untargetedComplete = "{\"timestamp\":\"2026-07-31T02:28:00Z\",\"payload\":{\"type\":\"task_complete\"}}"
            func current() -> CodexDesktopThreadSnapshot? {
                scanner.candidateSnapshots(since: .distantPast).first
            }
            guard write(desktopSessionMeta(id: id, originator: "codex_work_desktop") + "\n" + start, to: file),
                  setModificationDate(modified, for: file),
                  current()?.status == .running,
                  append("\n" + complete, to: file),
                  setModificationDate(modified, for: file), // Size alone must reveal an append.
                  current()?.status == .ended,
                  append("\n" + resumed, to: file),
                  current()?.status == .running,
                  current()?.startedAt == date("2026-07-31 10:20:00"),
                  append("\n" + oldComplete, to: file),
                  current()?.status == .running,
                  append("\n" + abort, to: file),
                  current()?.status == .ended,
                  current()?.lastActiveAt == date("2026-07-31 10:25:00"),
                  append("\n" + thirdStart, to: file),
                  current()?.status == .running,
                  current()?.startedAt == date("2026-07-31 10:27:00"),
                  append("\n" + untargetedComplete, to: file),
                  current()?.status == .ended
            else { return false }
            return true
        }
    }

    private static func testDesktopSessionSplitLine() -> Bool {
        withTemporaryDirectories { _, sessions in
            let id = sessionUUID
            let file = sessions.appendingPathComponent(rolloutURL(id: id).lastPathComponent)
            let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions, timeZone: shanghai)
            let start = Data("{\"timestamp\":\"2026-07-31T02:00:00Z\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"中文\"}}".utf8)
            guard let split = start.firstIndex(of: 0xE4) else { return false }
            let prefix = start.prefix(split + 1)
            let suffix = start.suffix(from: split + 1)
            func status() -> CodexDesktopThreadStatus? {
                scanner.candidateSnapshots(since: .distantPast).first?.status
            }
            guard write(desktopSessionMeta(id: id, originator: "codex_work_desktop") + "\n", to: file),
                  append(Data(prefix), to: file),
                  status() == .unknown,
                  append(Data(suffix), to: file),
                  status() == .running,
                  append("\n{\"timestamp\":\"2026-07-31T02:05:00Z\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"中文\"", to: file),
                  status() == .running,
                  append("}}", to: file),
                  status() == .ended
            else { return false }
            return true
        }
    }

    private static func testDesktopSessionFileReplacement() -> Bool {
        withTemporaryDirectories { _, sessions in
            let id = sessionUUID
            let file = sessions.appendingPathComponent(rolloutURL(id: id).lastPathComponent)
            let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions, timeZone: shanghai)
            let meta = desktopSessionMeta(id: id, originator: "codex_work_desktop")
            let start = "{\"timestamp\":\"2026-07-31T02:00:00Z\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"one\"}}"
            let completed = "{\"timestamp\":\"2026-07-31T02:05:00Z\",\"payload\":{\"type\":\"task_complete\",\"turn_id\":\"one\"}}"
            func status() -> CodexDesktopThreadStatus? {
                scanner.candidateSnapshots(since: .distantPast).first?.status
            }
            guard write(meta + "\n" + start + "\n" + String(repeating: "x", count: 600_000), to: file),
                  status() == .running,
                  write(meta + "\n" + start + "\n" + completed, to: file),
                  status() == .ended,
                  replaceAtomically(meta + "\n" + start, at: file),
                  status() == .running,
                  write(meta + "\n" + start.replacingOccurrences(of: "one", with: "two"), to: file),
                  append("\n" + completed, to: file),
                  status() == .running,
                  append("\n" + completed.replacingOccurrences(of: "one", with: "two"), to: file),
                  status() == .ended
            else { return false }
            return true
        }
    }

    private static func testLifecycleBlockBoundary() -> Bool {
        withTemporaryDirectories { _, sessions in
            let file = sessions.appendingPathComponent("rollout-block.jsonl")
            let meta = desktopSessionMeta(id: sessionUUID, originator: "codex_work_desktop")
            let start = #"{"payload":{"type":"task_started","turn_id":"中文","started_at":1234}}"#
            let abort = #"{"timestamp":"2026-07-31T02:22:00Z","payload":{"type":"turn_aborted","turn_id":"中文"}}"#
            let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions)
            func row() -> CodexDesktopThreadSnapshot? {
                scanner.candidateSnapshots(since: .distantPast).first
            }
            // Split the marker between reverse blocks, then split another one
            // between polls. A malformed extension must undo only the EOF view.
            let suffix = start.components(separatedBy: "task_")[1]
            let padding = String(repeating: "x", count: 256 * 1024 - suffix.utf8.count - 1)
            guard write(meta + "\n" + start + "\n" + padding, to: file),
                  row()?.startedAt == Date(timeIntervalSince1970: 1234),
                  row()?.status == .running,
                  append("\n" + String(abort.prefix(while: { $0 != "u" })), to: file),
                  row()?.status == .running,
                  append(String(abort.drop(while: { $0 != "u" })), to: file),
                  row()?.status == .ended,
                  append("invalid", to: file), row()?.status == .running,
                  append("\n" + abort, to: file), row()?.status == .ended else { return false }
            return row()?.lastActiveAt == date("2026-07-31 10:22:00")
        }
    }

    private static func testOversizedLifecycleAndNoise() -> Bool {
        withTemporaryDirectories { _, sessions in
            let file = sessions.appendingPathComponent("rollout-long.jsonl")
            let meta = desktopSessionMeta(id: sessionUUID, originator: "codex_work_desktop")
            let start = #"{"payload":{"type":"task_started","turn_id":"long","started_at":5678}}"#
            let blob = String(repeating: "x", count: 1_200_000)
            let noise = #"{"payload":{"type":"item_completed","text":""# + blob
            let end = #"{"payload":{"type":"task_complete","turn_id":"long","last_agent_message":""# + blob + #""}}"#
            let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions)
            func row() -> CodexDesktopThreadSnapshot? {
                scanner.candidateSnapshots(since: .distantPast).first
            }
            guard write(meta + "\n" + start + "\n" + noise, to: file),
                  row()?.status == .running,
                  append(blob, to: file), row()?.status == .running,
                  append("\"}}\n" + String(end.dropLast(2)), to: file), row()?.status == .running,
                  append("}}", to: file), row()?.status == .ended,
                  row()?.startedAt == Date(timeIntervalSince1970: 5678) else { return false }
            return row() == CodexDesktopSessionScanner(sessionsDirectory: sessions)
                .candidateSnapshots(since: .distantPast).first
        }
    }

    private static func testSameLengthSameDateOverwrite() -> Bool {
        withTemporaryDirectories { _, sessions in
            let file = sessions.appendingPathComponent("rollout-rewrite.jsonl")
            let index = sessions.deletingLastPathComponent().appendingPathComponent("session_index.jsonl")
            let meta = desktopSessionMeta(id: "rewrite", originator: "codex_work_desktop")
            let modified = date("2026-07-31 10:00:00")
            let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions)
            func replace(_ event: String, _ title: String) -> Bool {
                let json = "{\"payload\":{\"type\":\"\(event)\",\"turn_id\":\"a\"}}"
                return write(meta + "\n" + json.padding(toLength: 120, withPad: " ", startingAt: 0), to: file)
                    && write("{\"id\":\"rewrite\",\"thread_name\":\"\(title)\"}", to: index)
                    && setModificationDate(modified, for: file)
                    && setModificationDate(modified, for: index)
            }
            guard replace("task_started", "first"),
                  let old = scanner.candidateSnapshots(since: .distantPast).first,
                  old.title == "first", old.status == .running,
                  replace("response_item", "after"),
                  let fresh = scanner.candidateSnapshots(since: .distantPast).first else { return false }
            return fresh.title == "after" && fresh.status == .unknown
        }
    }

    private static func testDesktopSessionLargeHistoryCache() -> Bool {
        withTemporaryDirectories { _, sessions in
            let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions, timeZone: shanghai)
            let count = 600
            for index in 0..<count {
                let id = "history-\(index)"
                let file = sessions.appendingPathComponent(rolloutURL(id: id).lastPathComponent)
                guard write(desktopSessionMeta(id: id, originator: "codex_work_desktop") + "\n", to: file) else {
                    return false
                }
            }
            let unsupported = sessions.appendingPathComponent(rolloutURL(id: "unsupported").lastPathComponent)
            guard write(desktopSessionMeta(id: "unsupported", originator: "codex_exec")
                            + "\n" + String(repeating: "x", count: 1_000_000), to: unsupported)
            else { return false }
            let first = scanner.candidateSnapshots(since: .distantPast)
            let second = scanner.candidateSnapshots(since: .distantPast)
            guard first.count == count, second.count == count,
                  first.allSatisfy({ $0.status == .unknown }),
                  first == second, Set(second.map(\.id)).count == count else { return false }
            let changedID = "history-0"
            let changed = sessions.appendingPathComponent(rolloutURL(id: changedID).lastPathComponent)
            let start = "{\"timestamp\":\"2026-07-31T02:20:00Z\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"new\"}}"
            guard append(start, to: changed) else { return false }
            let third = scanner.candidateSnapshots(since: .distantPast)
            return third.count == count
                && third.first(where: { $0.id == changedID })?.status == .running
                && !third.contains(where: { $0.id == "unsupported" })
        }
    }

    private static func testInterruptedZombieTask() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let id = "20260731-101747"
            let eventsURL = tasks.appendingPathComponent(
                "\(id)-events.jsonl"
            )
            let lastActivity = date("2026-07-31 10:00:00")
            let now = lastActivity.addingTimeInterval(10 * 60 + 1)
            guard
                write("{\"type\":\"turn.started\"}\n", to: eventsURL),
                setModificationDate(lastActivity, for: eventsURL)
            else {
                return false
            }
            let parser = TaskStatusParser(
                tasksDirectory: tasks,
                workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions,
                timeZone: shanghai,
                tmuxStatusProvider: { _ in false }
            )
            guard let task = parser.snapshots(now: now).first,
                  task.status == .interrupted,
                  task.endedAt == lastActivity
            else {
                return false
            }
            let archived = TaskArchive.archiveCompletedRecords(
                in: tasks,
                snapshots: [task],
                timeZone: shanghai
            )
            return archived == Set([id])
                && !FileManager.default.fileExists(atPath: eventsURL.path)
        }
    }

    private static func testStaleRunLogInterruptedWithLiveTmux() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let id = "20260731-101747"
            let runLogURL = tasks.appendingPathComponent(
                "\(id)-run.log"
            )
            let lastActivity = date("2026-07-31 10:00:00")
            let now = lastActivity.addingTimeInterval(10 * 60 + 1)
            guard
                write("task output without exit code\n", to: runLogURL),
                setModificationDate(lastActivity, for: runLogURL)
            else {
                return false
            }
            let parser = TaskStatusParser(
                tasksDirectory: tasks,
                workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions,
                timeZone: shanghai,
                tmuxStatusProvider: { _ in true }
            )
            guard let task = parser.snapshots(now: now).first else {
                return false
            }
            return task.status == .interrupted
                && task.endedAt == lastActivity
        }
    }

    private static func testCompletionDetection() -> Bool {
        let startedAt = date("2026-07-31 10:17:47")
        let running = snapshot(
            startedAt: startedAt,
            status: .running
        )
        let initial = TaskCompletionDetector.evaluate(
            [running],
            state: nil,
            now: startedAt.addingTimeInterval(10)
        )
        guard initial.completedTasks.isEmpty else {
            return false
        }

        let done = snapshot(startedAt: startedAt, status: .done)
        let completed = TaskCompletionDetector.evaluate(
            [done],
            state: initial.state,
            now: startedAt.addingTimeInterval(20)
        )
        let repeated = TaskCompletionDetector.evaluate(
            [done],
            state: completed.state,
            now: startedAt.addingTimeInterval(30)
        )
        let fastSessionUUID =
            "019fb5f6-40d1-7383-ac0d-48b797170e08"
        let fastTask = TaskStatusSnapshot(
            id: "fast",
            startedAt: startedAt.addingTimeInterval(35),
            sessionUUID: fastSessionUUID,
            mode: .sync,
            taskName: "Fast",
            isBackgroundTask: false,
            status: .done,
            exitCode: 0,
            lastMessage: nil
        )
        let fastCompletion = TaskCompletionDetector.evaluate(
            [fastTask],
            state: repeated.state,
            now: startedAt.addingTimeInterval(40)
        )
        return completed.completedTasks.map(\.sessionUUID) == [
            sessionUUID
        ] && repeated.completedTasks.isEmpty
            && fastCompletion.completedTasks.map(\.sessionUUID) == [
                fastSessionUUID
            ]
    }

    private static func testNotificationStatePersistence() -> Bool {
        let suiteName = "TaskStatusParserTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            return false
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let expected = TaskNotificationState(
            lastScannedAt: date("2026-07-31 10:17:47"),
            unfinishedSessionUUIDs: [sessionUUID],
            notifiedSessionUUIDs: [
                "019fb5f6-40d1-7383-ac0d-48b797170e08"
            ]
        )
        let store = TaskStatusStore(defaults: defaults)
        store.notificationState = expected
        return TaskStatusStore(
            defaults: defaults
        ).notificationState == expected
    }

    private static func testSnapshotMerge() -> Bool {
        let july31 = date("2026-07-31 10:17:47")
        let august12 = date("2026-08-12 16:28:53")
        let august18 = date("2026-08-18 11:07:36")
        let snapshots = TaskStatusSnapshotMerger.merge([
            [
                snapshot(id: "20260731-101747", startedAt: july31),
                snapshot(id: "20260812-162853", startedAt: august12)
            ],
            [
                snapshot(id: "20260818-110736", startedAt: august18),
                snapshot(id: "20260812-162853", startedAt: august12),
                snapshot(id: "duplicate", startedAt: july31),
                snapshot(id: "duplicate", startedAt: august18)
            ]
        ])
        return snapshots.map(\.id) == [
            "20260818-110736",
            "duplicate",
            "20260812-162853",
            "20260731-101747"
        ] && TaskStatusSnapshotMerger.merge(
            [snapshots],
            limit: 2
        ).map(\.id) == ["20260818-110736", "duplicate"]
    }

    private static func testMultiDirectorySnapshots() -> Bool {
        withTemporaryDirectories { rootTasks, sessions in
            let appTasks = rootTasks.deletingLastPathComponent()
                .appendingPathComponent("app/.codex-tasks", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: appTasks,
                    withIntermediateDirectories: true
                )
            } catch {
                return false
            }
            let archives: [(URL, String, String, String)] = [
                (rootTasks, "20260731-101747", "2026-07-31", "old-root-one"),
                (rootTasks, "20260801-003850", "2026-08-01", "old-root-two"),
                (appTasks, "20260812-162853", "2026-08-12", "reset-signal-fallback"),
                (appTasks, "20260818-110736", "2026-08-18", "countdown-ceil-days")
            ]
            guard archives.allSatisfy({ directory, id, date, name in
                write(
                    "EXIT_CODE=0\n",
                    to: directory.appendingPathComponent("\(id)-events.jsonl")
                ) && write(
                    "/tmp/\(date)-\(name).md\n",
                    to: directory.appendingPathComponent("\(id)-events.brief")
                )
            }) else {
                return false
            }

            let snapshots = TaskStatusSnapshotMerger.merge([
                TaskStatusParser(
                    tasksDirectory: rootTasks,
                    workingDirectory: rootTasks.deletingLastPathComponent(),
                    codexSessionsDirectory: sessions,
                    timeZone: shanghai,
                    tmuxStatusProvider: { _ in false }
                ).snapshots(),
                TaskStatusParser(
                    tasksDirectory: appTasks,
                    workingDirectory: appTasks.deletingLastPathComponent(),
                    codexSessionsDirectory: sessions,
                    timeZone: shanghai,
                    tmuxStatusProvider: { _ in false }
                ).snapshots()
            ])
            return snapshots.map(\.id) == [
                "20260818-110736",
                "20260812-162853",
                "20260801-003850",
                "20260731-101747"
            ] && snapshots.map(\.taskName) == [
                "countdown-ceil-days",
                "reset-signal-fallback",
                "old-root-two",
                "old-root-one"
            ]
        }
    }

    private static func testArchiveCompletedRecords() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let doneID = "20260818-110736"
            let failedID = "20260818-110737"
            let runningID = "20260818-110738"
            guard [doneID, failedID, runningID].allSatisfy({ id in
                write(
                    id == doneID ? "EXIT_CODE=0\n" : "EXIT_CODE=1\n",
                    to: tasks.appendingPathComponent("\(id)-events.jsonl")
                ) && write(
                    "/tmp/\(id).md\n",
                    to: tasks.appendingPathComponent("\(id)-events.brief")
                ) && write(
                    "message",
                    to: tasks.appendingPathComponent("\(id)-last-message.md")
                ) && write(
                    "exit code: \(id == doneID ? 0 : 1)\n",
                    to: tasks.appendingPathComponent("\(id)-run.log")
                )
            }) else {
                return false
            }

            let runningEvents = tasks.appendingPathComponent(
                "\(runningID)-events.jsonl"
            )
            guard write("{\"type\":\"turn.started\"}\n", to: runningEvents),
                  write(
                    "",
                    to: tasks.appendingPathComponent("\(runningID)-run.log")
                  )
            else {
                return false
            }
            let parser = TaskStatusParser(
                tasksDirectory: tasks,
                workingDirectory: tasks.deletingLastPathComponent(),
                codexSessionsDirectory: sessions,
                timeZone: shanghai,
                tmuxStatusProvider: { _ in true }
            )
            let snapshots = parser.snapshots()
            guard snapshots.first(where: { $0.id == doneID })?.status == .done,
                  snapshots.first(where: { $0.id == failedID })?.status == .failed,
                  snapshots.first(where: { $0.id == runningID })?.status == .running
            else {
                return false
            }

            let archived = TaskArchive.archiveCompletedRecords(
                in: tasks,
                snapshots: snapshots
            )
            let archivedDirectory = tasks.appendingPathComponent(
                "archived",
                isDirectory: true
            )
            let doneFilesArchived = [
                "-events.jsonl", "-events.brief", "-last-message.md", "-run.log"
            ].allSatisfy {
                FileManager.default.fileExists(
                    atPath: archivedDirectory.appendingPathComponent(doneID + $0).path
                )
            }
            let nonDoneFilesRemain = [failedID, runningID].allSatisfy { id in
                FileManager.default.fileExists(
                    atPath: tasks.appendingPathComponent(id + "-events.jsonl").path
                )
            }
            let remainingIDs = parser.snapshots().map(\.id)
            return archived == Set([doneID])
                && doneFilesArchived
                && nonDoneFilesRemain
                && !remainingIDs.contains(doneID)
                && Set(remainingIDs) == Set([failedID, runningID])
        }
    }

    private static func testArchiveSingleRecord() -> Bool {
        withTemporaryDirectories { tasks, _ in
            let selectedID = "20260818-110736"
            let peerID = "20260818-110737"
            let suffixes = [
                "-events.jsonl",
                "-events.brief",
                "-last-message.md",
                "-run.log"
            ]
            guard [selectedID, peerID].allSatisfy({ id in
                suffixes.allSatisfy { suffix in
                    write(
                        "\(id)\(suffix)",
                        to: tasks.appendingPathComponent(id + suffix)
                    )
                }
            }) else {
                return false
            }

            guard TaskArchive.archiveRecord(id: selectedID, in: tasks) else {
                return false
            }
            let archivedDirectory = tasks.appendingPathComponent(
                "archived",
                isDirectory: true
            )
            let selectedFilesArchived = suffixes.allSatisfy { suffix in
                FileManager.default.fileExists(
                    atPath: archivedDirectory.appendingPathComponent(
                        selectedID + suffix
                    ).path
                )
            }
            let selectedFilesRemoved = suffixes.allSatisfy { suffix in
                !FileManager.default.fileExists(
                    atPath: tasks.appendingPathComponent(selectedID + suffix).path
                )
            }
            let peerFilesRemain = suffixes.allSatisfy { suffix in
                FileManager.default.fileExists(
                    atPath: tasks.appendingPathComponent(peerID + suffix).path
                )
            }
            return selectedFilesArchived
                && selectedFilesRemoved
                && peerFilesRemain
                && !TaskArchive.archiveRecord(id: "invalid", in: tasks)
        }
    }

    private static func testOrphanSessionRemoval() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let orphanUUID = "019fb5f6-40d1-7383-ac0d-48b797170e09"
            let orphanLine =
                "2026-07-31 10:17:47 \(orphanUUID) sync /tmp/dual-window-core.md\n"
            let peerLine =
                "2026-07-31 10:18:00 \(sessionUUID) sync /tmp/peer.md\n"
            let invalidLine = "not a session line\n"
            guard write(
                orphanLine + invalidLine + peerLine,
                to: tasks.appendingPathComponent("sessions.log")
            ) else {
                return false
            }

            let parser = makeParser(tasks: tasks, sessions: sessions)
            guard let orphan = parser.snapshots().first(
                where: { $0.sessionUUID == orphanUUID }
            ) else {
                return false
            }
            guard TaskArchive.removeSessionEntry(
                sessionUUID: orphanUUID,
                startedAt: orphan.startedAt,
                in: tasks,
                timeZone: shanghai
            ) else {
                return false
            }

            let remaining = try? String(
                contentsOf: tasks.appendingPathComponent("sessions.log"),
                encoding: .utf8
            )
            return remaining == invalidLine + peerLine
                && parser.snapshots().first(
                    where: { $0.sessionUUID == orphanUUID }
                ) == nil
                && parser.snapshots().contains {
                    $0.sessionUUID == sessionUUID
                }
        }
    }

    private static func testTerminalOrphanCleanup() -> Bool {
        withTemporaryDirectories { tasks, sessions in
            let failedUUID = "019fb5f6-40d1-7383-ac0d-48b797170e09"
            let doneUUID = "019fb5f6-40d1-7383-ac0d-48b797170e10"
            let failedLine =
                "2026-07-31 10:17:47 \(failedUUID) sync /tmp/failed.md\n"
            let doneLine =
                "2026-07-31 10:18:00 \(doneUUID) sync /tmp/done.md\n"
            let peerLine =
                "2026-07-31 10:19:00 \(sessionUUID) sync /tmp/peer.md\n"
            guard write(
                failedLine + doneLine + peerLine,
                to: tasks.appendingPathComponent("sessions.log")
            ) else {
                return false
            }

            let archived = TaskArchive.archiveCompletedRecords(
                in: tasks,
                snapshots: [
                    TaskStatusSnapshot(
                        id: "session-1-0",
                        startedAt: date("2026-07-31 10:17:47"),
                        sessionUUID: failedUUID,
                        mode: .sync,
                        taskName: "failed",
                        isBackgroundTask: false,
                        status: .failed,
                        exitCode: nil,
                        lastMessage: nil
                    ),
                    TaskStatusSnapshot(
                        id: "session-2-1",
                        startedAt: date("2026-07-31 10:18:00"),
                        sessionUUID: doneUUID,
                        mode: .sync,
                        taskName: "done",
                        isBackgroundTask: false,
                        status: .done,
                        exitCode: 0,
                        lastMessage: nil
                    )
                ],
                timeZone: shanghai
            )
            let remaining = try? String(
                contentsOf: tasks.appendingPathComponent("sessions.log"),
                encoding: .utf8
            )
            return archived.isEmpty && remaining == peerLine
        }
    }

    private static func desktopSessionMeta(
        id: String,
        originator: String
    ) -> String {
        """
        {"type":"session_meta","payload":{"originator":"\(originator)","thread_source":"user","id":"\(id)","cwd":"/Users/openclaw/Projects/MXDT"}}
        """
    }

    private static func rolloutURL(id: String) -> URL {
        URL(
            fileURLWithPath:
                "/tmp/rollout-2026-07-31T10-00-00-\(id).jsonl"
        )
    }

    private static func snapshot(
        id: String = "test",
        startedAt: Date,
        status: TaskExecutionStatus = .done
    ) -> TaskStatusSnapshot {
        TaskStatusSnapshot(
            id: id,
            startedAt: startedAt,
            sessionUUID: sessionUUID,
            mode: .sync,
            taskName: "Test",
            isBackgroundTask: false,
            status: status,
            exitCode: status == .done ? 0 : nil,
            lastMessage: nil
        )
    }

    private static func date(_ value: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = shanghai
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: value)!
    }

    private static func withTemporaryDirectories(
        _ body: (URL, URL) -> Bool
    ) -> Bool {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "CodexQuotaTaskTests-\(UUID().uuidString)",
                isDirectory: true
            )
        let tasks = root.appendingPathComponent(
            ".codex-tasks",
            isDirectory: true
        )
        let sessions = root.appendingPathComponent(
            "sessions",
            isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(
                at: tasks,
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: sessions,
                withIntermediateDirectories: true
            )
        } catch {
            return false
        }
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        return body(tasks, sessions)
    }

    private static func write(_ contents: String, to url: URL) -> Bool {
        do {
            try Data(contents.utf8).write(to: url)
            return true
        } catch {
            return false
        }
    }

    private static func append(_ contents: String, to url: URL) -> Bool {
        append(Data(contents.utf8), to: url)
    }

    private static func append(_ contents: Data, to url: URL) -> Bool {
        guard let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: contents)
            return true
        } catch {
            return false
        }
    }

    private static func replaceAtomically(_ contents: String, at url: URL) -> Bool {
        do {
            try Data(contents.utf8).write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func setModificationDate(
        _ date: Date,
        for url: URL
    ) -> Bool {
        do {
            try FileManager.default.setAttributes(
                [.modificationDate: date],
                ofItemAtPath: url.path
            )
            return true
        } catch {
            return false
        }
    }
}

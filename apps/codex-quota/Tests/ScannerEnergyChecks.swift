import Darwin
import Foundation
import CryptoKit

/// Isolate peak RSS from the test runner, SwiftUI and other tests. No real sessions.
@main
enum ScannerEnergyChecks {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let sessions = root.appendingPathComponent("sessions")
        try manager.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("rollout-energy.jsonl")
        let titles = root.appendingPathComponent("session_index.jsonl")
        try Data(#"{"id":"fixture","thread_name":"first"}"#.utf8).write(to: titles)
        let meta = #"{"type":"session_meta","payload":{"id":"fixture","originator":"codex_work_desktop"}}"#
        let start = #"{"payload":{"type":"task_started","turn_id":"one","started_at":1000000}}"#
        let end = #"{"timestamp":"2026-12-27T00:00:00Z","payload":{"type":"task_complete","turn_id":"one"}}"#
        try Data((meta + "\n" + start + "\n").utf8).write(to: file)
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        try out.seekToEnd()
        let blob = Data(repeating: 65, count: 1024 * 1024)
        let prefix = Data(#"{"type":"response_item","image":""#.utf8)
        let suffix = Data("\"}\n".utf8)
        func noise() throws {
            try out.write(contentsOf: prefix)
            try out.write(contentsOf: blob)
            try out.write(contentsOf: suffix)
        }
        for _ in 0..<64 { try noise() }
        let scanner = CodexDesktopSessionScanner(sessionsDirectory: sessions)
        func scan(_ phase: String, _ expected: CodexDesktopThreadStatus, using reader: CodexDesktopSessionScanner? = nil) {
            var info = rusage()
            let begin = clock()
            let rows = (reader ?? scanner).candidateSnapshots(since: .distantPast)
            let ms = Double(clock() - begin) * 1000 / Double(CLOCKS_PER_SEC)
            precondition(rows.count == 1 && rows[0].status == expected, phase)
            precondition(rows[0].startedAt == Date(timeIntervalSince1970: 1000000), phase)
            let last = expected == .running ? 1000000.0 : 1798329600.0
            precondition(rows[0].lastActiveAt == Date(timeIntervalSince1970: last), phase)
            precondition(getrusage(RUSAGE_SELF, &info) == 0)
            print("\(phase) cpu_ms=\(ms) peak_MB=\(Double(info.ru_maxrss) / 1e6)")
        }
        scan("cold", .running)
        precondition(scanner.openCount == 1 && scanner.coldCount == 1)
        scan("unchanged", .running)
        precondition(scanner.openCount == 1, "Reopened unchanged history")
        for _ in 0..<3 {
            try noise()
            scan("large-append", .running)
        }
        try out.write(contentsOf: prefix)
        for _ in 0..<3 {
            try out.write(contentsOf: blob)
            scan("unfinished-line", .running)
        }
        try out.write(contentsOf: suffix)
        try out.write(contentsOf: Data(end.utf8))
        scan("completion-without-newline", .ended)
        scan("unchanged-after-end", .ended)
        precondition(scanner.coldCount == 1, "Large append restarted a cold scan")
        precondition(scanner.openCount == 8 && scanner.titleReadCount == 1)
        let old = scanner.candidateSnapshots(since: .distantPast)
        precondition(old.first?.title == "first")
        try Data(#"{"id":"fixture","thread_name":"after"}"#.utf8).write(to: titles, options: .atomic)
        precondition(scanner.candidateSnapshots(since: .distantPast).first?.title == "after")
        precondition(scanner.openCount == 8 && scanner.titleReadCount == 2)
        try manager.removeItem(at: titles)
        precondition(scanner.candidateSnapshots(since: .distantPast).first?.title == "Codex")
        // A non-lifecycle record can contain a real marker as a field value.
        // A string search alone must not cause a giant allocation or an end.
        try out.write(contentsOf: Data("\n".utf8))
        try out.write(contentsOf: Data(#"{"tag":"task_started","payload":{"type":"item_completed","text":""#.utf8))
        for _ in 0..<96 { try out.write(contentsOf: blob) }
        scan("embedded-marker-partial", .ended)
        try out.write(contentsOf: Data("\"}}\n".utf8))
        scan("embedded-marker-complete", .ended)
        precondition(scanner.coldCount == 1 && scanner.checkpointWriteCount == 0)
        let cache = root.appendingPathComponent("cache/large-history")
        let seed = CodexDesktopSessionScanner(sessionsDirectory: sessions, checkpointURL: cache)
        scan("checkpoint-cold", .ended, using: seed)
        precondition(seed.coldCount == 1 && seed.checkpointWriteCount == 1)
        let restored = CodexDesktopSessionScanner(sessionsDirectory: sessions, checkpointURL: cache)
        scan("checkpoint-warm", .ended, using: restored)
        precondition(restored.coldCount == 0 && restored.checkpointWriteCount == 0)
        try checkRestarts(in: root, blob: blob)
        try checkReplayBounds(in: root)
        var info = rusage()
        precondition(getrusage(RUSAGE_SELF, &info) == 0)
        guard info.ru_maxrss < 80 * 1024 * 1024 else {
            print("FAIL: scanner peak RSS exceeded 80 MiB")
            exit(1)
        }
    }

    private static func checkRestarts(in root: URL, blob: Data) throws {
        let sessions = root.appendingPathComponent("private-test-sessions")
        let cache = root.appendingPathComponent("cache/checkpoints")
        let file = sessions.appendingPathComponent("rollout-private-test-file.jsonl")
        let titles = root.appendingPathComponent("session_index.jsonl")
        let manager = FileManager.default
        try manager.createDirectory(at: sessions, withIntermediateDirectories: true)
        let meta = #"{"type":"session_meta","payload":{"id":"private-fixture-A","originator":"codex_work_desktop","cwd":"/private-home"}}"#
        let turn = "private-turn-e\u{301}"
        let start = "{\"payload\":{\"type\":\"task_started\",\"turn_id\":\"\(turn)\",\"started_at\":1000000}}"
        let end = #"{"payload":{"type":"task_complete","turn_id":"private-turn-é"}}"#
        let header = Data((meta + "\n" + start + "\n").utf8)
        try Data(#"{"id":"private-fixture-A","thread_name":"private-title"}"#.utf8).write(to: titles)
        try header.write(to: file)
        func scanner() -> CodexDesktopSessionScanner {
            CodexDesktopSessionScanner(sessionsDirectory: sessions, checkpointURL: cache)
        }
        @discardableResult
        func check(_ reader: CodexDesktopSessionScanner, cold: Int, status: CodexDesktopThreadStatus = .running,
                   starts: TimeInterval = 1_000_000) -> CodexDesktopThreadSnapshot {
            let rows = reader.candidateSnapshots(since: .distantPast)
            precondition(rows.count == 1 && rows[0].status == status && reader.coldCount == cold)
            precondition(rows[0].startedAt == Date(timeIntervalSince1970: starts))
            return rows[0]
        }

        check(scanner(), cold: 1)
        precondition(!manager.fileExists(atPath: cache.path))
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        try out.seekToEnd()
        for _ in 0..<4 { try out.write(contentsOf: blob) }
        try out.write(contentsOf: Data("private-anchor\n".utf8))
        let first = scanner()
        precondition(check(first, cold: 1).title == "private-title")
        check(first, cold: 1)
        precondition(first.checkpointWriteCount == 1)
        let encoded = try Data(contentsOf: cache)
        precondition(encoded.count < 2048)
        for forbidden in ["private-", "task_started", "session_meta", "AAAAAAAAAAAAAAAA", root.path] {
            precondition(encoded.range(of: Data(forbidden.utf8)) == nil, "Checkpoint leaked session bytes")
        }

        let warm = scanner()
        try Data(#"{"id":"private-fixture-A","thread_name":"fresh-title"}"#.utf8).write(to: titles)
        precondition(check(warm, cold: 0).title == "fresh-title")
        try out.write(contentsOf: Data((end.replacingOccurrences(of: "é", with: "z") + "\n").utf8))
        check(scanner(), cold: 0)
        try out.write(contentsOf: Data(end.utf8))
        check(scanner(), cold: 0, status: .ended)
        check(warm, cold: 0, status: .ended)
        precondition(warm.checkpointWriteCount == 0)
        let beforeAppend = try Data(contentsOf: cache)
        precondition(beforeAppend == encoded)
        try out.write(contentsOf: Data("\n".utf8))
        for index in 1...16 {
            try out.write(contentsOf: blob)
            try out.write(contentsOf: Data("\n".utf8))
            check(warm, cold: 0, status: .ended)
            precondition(warm.checkpointWriteCount == (index < 16 ? 0 : 1))
        }
        check(scanner(), cold: 0, status: .ended)

        // Same inode and size, same header, same anchor, restored mtime.
        let date = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
        try out.seek(toOffset: UInt64(meta.utf8.count + 1))
        try out.write(contentsOf: Data(start.replacingOccurrences(of: "1000000", with: "2000000").utf8))
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        check(scanner(), cold: 1, status: .ended, starts: 2_000_000)

        // A growing file must also match both ends of the saved prefix.
        let length = try out.seekToEnd()
        try out.seek(toOffset: length - 2)
        try out.write(contentsOf: Data("X\n\n".utf8))
        check(scanner(), cold: 1, status: .ended, starts: 2_000_000)
        try out.seek(toOffset: 0)
        try out.write(contentsOf: Data(meta.replacingOccurrences(of: "fixture-A", with: "fixture-B").utf8))
        try out.seekToEnd()
        try out.write(contentsOf: Data("\n".utf8))
        let changed = check(scanner(), cold: 1, status: .ended, starts: 2_000_000)
        precondition(changed.id == "private-fixture-B")
        try out.truncate(atOffset: 4 * 1024 * 1024)
        check(scanner(), cold: 1, starts: 2_000_000)
        let replacement = try Data(contentsOf: file)
        try replacement.write(to: file, options: .atomic)
        check(scanner(), cold: 1, starts: 2_000_000)
        check(scanner(), cold: 0, starts: 2_000_000)

        // Use a current single-record cache for malformed-data and range checks.
        try manager.removeItem(at: cache)
        check(scanner(), cold: 1, starts: 2_000_000)
        let valid = try Data(contentsOf: cache)
        func reject(_ damaged: Data) throws {
            try damaged.write(to: cache, options: .atomic)
            check(scanner(), cold: 1, starts: 2_000_000)
        }
        try reject(valid.dropLast())
        try reject(Data(repeating: 0, count: 300 * 1024))
        let row = Data(valid.dropFirst(SHA256.Digest.byteCount + 3))
        func framed(_ rows: [Data]) -> Data {
            var payload = Data("v2".utf8)
            for row in rows { payload.append(10); payload.append(row) }
            return Data(SHA256.hash(data: payload)) + payload
        }
        try reject(framed([row, row]))
        try reject(framed(Array(repeating: row, count: 129)))
        try reject(framed([Data(repeating: 32, count: 2049)]))
        var invalid = try JSONSerialization.jsonObject(with: row) as! [String: Any]
        var committed = invalid["committed"] as! [String: Any]
        var proof = committed["startProof"] as! [String: Any]
        proof["offset"] = NSNumber(value: UInt64.max)
        committed["startProof"] = proof
        var invalidProof = invalid
        invalidProof["committed"] = committed
        try reject(framed([try JSONSerialization.data(withJSONObject: invalidProof)]))
        invalid["pendingStart"] = NSNumber(value: UInt64.max)
        try reject(framed([try JSONSerialization.data(withJSONObject: invalid)]))
        invalid["pendingStart"] = 12_345
        try reject(framed([try JSONSerialization.data(withJSONObject: invalid)]))
        check(scanner(), cold: 0, starts: 2_000_000)

        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(("\n" + end.dropLast(2)).utf8))
        try manager.removeItem(at: cache)
        check(scanner(), cold: 1, starts: 2_000_000)
        check(scanner(), cold: 0, starts: 2_000_000)
        try writer.write(contentsOf: Data("}}".utf8))
        check(scanner(), cold: 0, status: .ended, starts: 2_000_000)
        print("checkpoint: privacy, restart, Unicode, write budget, invalidation and corrupt cache passed")
    }

    private static func checkReplayBounds(in root: URL) throws {
        let sessions = root.appendingPathComponent("replay-sessions")
        let cache = root.appendingPathComponent("cache/replay")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let file = sessions.appendingPathComponent("rollout-replay.jsonl")
        let meta = #"{"type":"session_meta","payload":{"id":"fixture","originator":"codex_work_desktop"}}"#
        let start = #"{"payload":{"type":"task_started","turn_id":"one","started_at":1000000}}"#
        let end = #"{"payload":{"type":"task_complete","turn_id":"one"}}"#
        try Data((meta + "\n").utf8).write(to: file)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        let middle: UInt64 = 2 * 1024 * 1024
        try writer.seek(toOffset: middle - 1)
        try writer.write(contentsOf: Data(("\n" + start + "\n" + end + "\n").utf8))
        try writer.seek(toOffset: 5 * 1024 * 1024)
        try writer.write(contentsOf: Data("\n".utf8))
        func check(_ label: String, _ status: CodexDesktopThreadStatus, _ began: TimeInterval, cold: Int) -> Bool {
            let reader = CodexDesktopSessionScanner(sessionsDirectory: sessions, checkpointURL: cache)
            let row = reader.candidateSnapshots(since: .distantPast).first
            let ok = reader.coldCount == cold && row?.status == status
                && row?.startedAt == Date(timeIntervalSince1970: began)
            print("\(label) cold=\(reader.coldCount) matched=\(ok)")
            return ok
        }
        func overwriteAndAppend(_ record: String, at offset: UInt64) throws {
            try writer.seek(toOffset: offset)
            try writer.write(contentsOf: Data(record.utf8))
            try writer.seekToEnd()
            try writer.write(contentsOf: Data("\n".utf8))
        }
        precondition(check("seed", .ended, 1_000_000, cold: 1))
        try writer.write(contentsOf: Data("\n".utf8))
        precondition(check("ordinary-append", .ended, 1_000_000, cold: 0))
        // Change the middle of an existing prefix without disturbing either end.
        let newStart = start.replacingOccurrences(of: "one", with: "two")
        try overwriteAndAppend(newStart, at: middle)
        let changedID = check("changed-start-id", .running, 1_000_000, cold: 1)
        try overwriteAndAppend(end.replacingOccurrences(of: "one", with: "two"),
                               at: middle + UInt64(start.utf8.count) + 1)
        let changedEnd = check("changed-end-id", .ended, 1_000_000, cold: 1)
        try overwriteAndAppend(newStart.replacingOccurrences(of: "1000000", with: "2000000"), at: middle)
        let changedDate = check("changed-start-time", .ended, 2_000_000, cold: 1)
        // A sparse gap followed by a new start must use the bounded reverse
        // search instead of replaying one GiB since the last checkpoint.
        let oldEnd = try writer.seekToEnd()
        try writer.seek(toOffset: oldEnd + 1024 * 1024 * 1024)
        try writer.write(contentsOf: Data(("\n" + start + "\n").utf8))
        let oversized = check("oversized-append", .running, 1_000_000, cold: 1)
        precondition(changedID && changedEnd && changedDate && oversized)

        // The projected text of a giant lifecycle record cannot prove the
        // original bytes. A subsequent append has to take the reverse path.
        let giant = String(end.dropLast()) + ",\"text\":\"" + String(repeating: "x", count: 300 * 1024) + "\"}\n"
        try writer.write(contentsOf: Data(giant.utf8))
        try FileManager.default.removeItem(at: cache)
        precondition(check("giant-seed", .ended, 1_000_000, cold: 1))
        try writer.write(contentsOf: Data("\n".utf8))
        precondition(check("unverifiable-record", .ended, 1_000_000, cold: 1))
    }
}

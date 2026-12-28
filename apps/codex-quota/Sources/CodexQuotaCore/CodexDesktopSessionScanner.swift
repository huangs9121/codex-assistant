import Foundation
import CryptoKit
import Darwin

public enum CodexDesktopThreadSource: Equatable, Sendable {
    case user
    case subagent
}

public struct CodexCLIProcess: Equatable, Sendable {
    public let pid: Int
    public let tty: String?
    public init(pid: Int, tty: String?) { self.pid = pid; self.tty = tty }

    public static func sessions(owners: [String: Int], processList: String) -> [String: Self] {
        var live: [Int: CodexCLIProcess] = [:]
        for line in processList.split(separator: "\n") {
            let parts = line.split(maxSplits: 3, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 4, let currentPID = Int(parts[0]) else { continue }
            let description = "\(parts[2]) \(parts[3])"
            guard URL(fileURLWithPath: String(parts[2])).lastPathComponent == "codex",
                  !description.contains("app-server"), parts[1] != "??" else { continue }
            let tty = String(parts[1])
            live[currentPID] = CodexCLIProcess(pid: currentPID, tty: tty)
        }
        let cli = owners.reduce(into: [String: CodexCLIProcess]()) { result, item in
            if let process = live[item.value] { result[item.key] = process }
        }
        return cli
    }
}

public enum CodexDesktopThreadStatus: Equatable, Sendable {
    case running
    case ended
    case unknown
}

public struct CodexDesktopThreadSnapshot: Equatable, Sendable {
    public let id: String
    public let parentThreadID: String?
    public let title: String
    public let source: CodexDesktopThreadSource
    public let startedAt: Date
    public let lastActiveAt: Date
    public let status: CodexDesktopThreadStatus
    public let createdByCLI: Bool

    public init(
        id: String,
        parentThreadID: String? = nil,
        title: String,
        source: CodexDesktopThreadSource,
        startedAt: Date,
        lastActiveAt: Date,
        status: CodexDesktopThreadStatus,
        createdByCLI: Bool = false
    ) {
        self.id = id
        self.parentThreadID = parentThreadID
        self.title = title
        self.source = source
        self.startedAt = startedAt
        self.lastActiveAt = lastActiveAt
        self.status = status
        self.createdByCLI = createdByCLI
    }

    public func reconcilingOwner(isOwned: Bool) -> Self {
        guard status == .running, !isOwned else { return self }
        return Self(id: id, parentThreadID: parentThreadID, title: title,
                    source: source, startedAt: startedAt, lastActiveAt: lastActiveAt,
                    status: .unknown, createdByCLI: createdByCLI)
    }

    public var isRunning: Bool {
        status == .running
    }
}

public final class CodexDesktopSessionScanner: @unchecked Sendable {
    private let cacheLock = NSLock()
    private let checkpointURL: URL?
    private var checkpoints: [FileIdentity: Checkpoint] = [:]
    private var checkpointsLoaded = false
    private var checkpointsDirty = false
    private var snapshotCache: [URL: CachedSession] = [:]
    private var titleCache: (stamp: FileStamp, values: [String: String])?
    #if SCANNER_ENERGY_CHECKS
    private(set) var openCount = 0
    private(set) var coldCount = 0
    private(set) var checkpointWriteCount = 0
    private(set) var titleReadCount = 0
    #endif
    public static let displayLimit = 8

    public let sessionsDirectory: URL
    public let timeZone: TimeZone

    public init(
        sessionsDirectory: URL,
        timeZone: TimeZone = .current,
        checkpointURL: URL? = nil
    ) {
        self.checkpointURL = checkpointURL?.isFileURL == true ? checkpointURL : nil
        self.sessionsDirectory = sessionsDirectory
        self.timeZone = timeZone
    }

    public func snapshots(now: Date = Date()) -> [CodexDesktopThreadSnapshot] {
        Self.visibleSnapshots(candidateSnapshots(now: now), now: now, timeZone: timeZone)
    }

    /// 未按展示规则截断的近期候选。树投影必须基于这组数据建关系。
    public func candidateSnapshots(
        now: Date = Date(),
        since: Date? = nil
    ) -> [CodexDesktopThreadSnapshot] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let initialLoad = !checkpointsLoaded
        if let checkpointURL, initialLoad {
            checkpoints = Checkpoint.load(from: checkpointURL)
            checkpointsLoaded = true
        }
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .isRegularFileKey
        ]
        var snapshots: [CodexDesktopThreadSnapshot] = []
        let titles = sessionTitles(
            in: sessionsDirectory.deletingLastPathComponent()
        )

        let urls: [URL]
        if let since {
            urls = Self.sessionFiles(
                in: sessionsDirectory,
                since: since,
                resourceKeys: keys
            )
        } else {
            urls = Self.sessionDirectories(
                in: sessionsDirectory,
                now: now,
                timeZone: timeZone
            ).flatMap { directory in
                (try? FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]
                )) ?? []
            }
        }

        // A full history walk also identifies files that no longer exist.
        // Keep compact snapshots for every existing file; the cursor contains no raw lines.
        if since == .distantPast {
            let present = Set(urls)
            snapshotCache = snapshotCache.filter { present.contains($0.key) }
        }

        for url in urls {
            guard
                url.pathExtension == "jsonl",
                url.lastPathComponent.hasPrefix("rollout-"),
                let values = try? url.resourceValues(forKeys: keys),
                values.isRegularFile == true,
                let modificationDate = values.contentModificationDate,
                since.map({ modificationDate >= $0 }) ?? true,
                let snapshot = autoreleasepool(invoking: {
                    cachedSnapshot(at: url, modified: modificationDate, now: now)
                })
            else {
                continue
            }
            if snapshot.source == .user, let title = titles[snapshot.id] {
                snapshots.append(CodexDesktopThreadSnapshot(
                    id: snapshot.id, parentThreadID: snapshot.parentThreadID,
                    title: title, source: snapshot.source, startedAt: snapshot.startedAt,
                    lastActiveAt: snapshot.lastActiveAt, status: snapshot.status,
                    createdByCLI: snapshot.createdByCLI
                ))
            } else { snapshots.append(snapshot) }
        }

        if since == .distantPast, !checkpoints.isEmpty, initialLoad || checkpointsDirty {
            let present = Set(snapshotCache.values.lazy.filter { $0.stamp.size >= Checkpoint.minimum }
                .map(\.stamp.identity))
            // Don't rewrite just for deletions unless stale entries filled the cache.
            let wasFull = checkpoints.count == Checkpoint.capacity
            checkpoints = checkpoints.filter { present.contains($0.key) }
            if wasFull && checkpoints.count < Checkpoint.capacity { checkpointsDirty = true }
        }
        flushCheckpoints()
        return Self.deduplicatedSnapshots(snapshots).sorted { $0.id < $1.id }
    }

    // The directory walk and this lookup share cacheLock. Verify identity and
    // nanosecond times before opening any unchanged historical file.
    private func cachedSnapshot(at url: URL, modified: Date, now: Date) -> CodexDesktopThreadSnapshot? {
        let cached = snapshotCache[url]
        if let cached, Self.fileStamp(at: url) == cached.stamp {
            return cached.snapshot
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            snapshotCache.removeValue(forKey: url)
            return nil
        }
        defer { try? handle.close() }
        #if SCANNER_ENERGY_CHECKS
        openCount += 1
        #endif
        guard let stamp = Self.fileStamp(for: handle), let line = Self.firstLine(in: handle) else {
            snapshotCache.removeValue(forKey: url)
            return nil
        }
        guard Self.supportedSessionMeta(from: line) != nil else {
            snapshotCache[url] = CachedSession(stamp: stamp, headerHash: nil, cursor: nil, snapshot: nil)
            return nil
        }
        // A cursor retains only offsets, the anchor and lifecycle fields. No
        // raw session header or partial line competes with active threads.
        let headerHash = line.hashValue
        var previous: ActivityCursor?
        if let cached, cached.stamp.identity == stamp.identity,
           let cursor = cached.cursor, stamp.size > cursor.offset,
           cached.headerHash == headerHash, Self.matchesAnchor(cursor, in: handle) {
            previous = cursor
        } else if cached == nil, let saved = checkpoints[stamp.identity] {
            previous = saved.restored(in: handle, header: line, current: stamp)
        }
        #if SCANNER_ENERGY_CHECKS
        if previous == nil { coldCount += 1 }
        #endif
        let cursor = previous?.offset == stamp.size ? previous
            : Self.readActivity(in: handle, through: stamp.size, after: previous, modificationDate: modified,
                                trackRecords: checkpointURL != nil)
        let snapshot = Self.snapshot(fromSessionMetaLine: line, fileURL: url,
                                     modificationDate: modified, now: now, timeZone: timeZone,
                                     activity: cursor?.visibleSummary
                                         ?? ActivitySummary(lastActiveAt: modified))
        if let cursor, let snapshot {
            if checkpointURL != nil, stamp.size >= Checkpoint.minimum, Self.fileStamp(for: handle) == stamp {
                stageCheckpoint(for: stamp, header: line, cursor: cursor, cold: previous == nil)
            }
            snapshotCache[url] = CachedSession(stamp: stamp, headerHash: headerHash,
                                               cursor: cursor, snapshot: snapshot)
        } else {
            snapshotCache.removeValue(forKey: url)
        }
        return snapshot
    }

    /// 为跨日期父任务精确查找会话头；只按 ID 匹配，不从显示名称推断。
    public func snapshot(forID id: String, now: Date = Date()) -> CodexDesktopThreadSnapshot? {
        if let recent = candidateSnapshots(now: now).first(where: { $0.id == id }) {
            return recent
        }
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for case let url as URL in enumerator {
            guard
                url.pathExtension == "jsonl",
                url.lastPathComponent.hasPrefix("rollout-"),
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                values.isRegularFile == true,
                let modificationDate = values.contentModificationDate,
                let line = Self.firstLine(in: url),
                let snapshot = Self.snapshot(
                    fromSessionMetaLine: line,
                    fileURL: url,
                    modificationDate: modificationDate,
                    now: now,
                    timeZone: timeZone,
                    matchingID: id,
                    activity: Self.activitySummary(in: url, modificationDate: modificationDate)
                )
            else { continue }
            return snapshot
        }
        return nil
    }

    public static func sessionDirectories(
        in sessionsDirectory: URL,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [URL] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(
            byAdding: .day,
            value: -1,
            to: today
        ) ?? today

        return [today, yesterday].map { date in
            let components = calendar.dateComponents(
                [.year, .month, .day],
                from: date
            )
            return sessionsDirectory
                .appendingPathComponent(
                    String(format: "%04d", components.year ?? 0),
                    isDirectory: true
                )
                .appendingPathComponent(
                    String(format: "%02d", components.month ?? 0),
                    isDirectory: true
                )
                .appendingPathComponent(
                    String(format: "%02d", components.day ?? 0),
                    isDirectory: true
                )
        }
    }

    private static func sessionFiles(
        in sessionsDirectory: URL,
        since: Date,
        resourceKeys: Set<URLResourceKey>
    ) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }.filter { url in
            guard
                url.pathExtension == "jsonl",
                url.lastPathComponent.hasPrefix("rollout-"),
                let values = try? url.resourceValues(forKeys: resourceKeys),
                values.isRegularFile == true,
                let modificationDate = values.contentModificationDate
            else {
                return false
            }
            return modificationDate >= since
        }
    }

    private func sessionTitles(in codexDirectory: URL) -> [String: String] {
        let url = codexDirectory.appendingPathComponent("session_index.jsonl")
        guard let stamp = Self.fileStamp(at: url) else {
            titleCache = nil
            return [:]
        }
        if let cached = titleCache, cached.stamp == stamp { return cached.values }
        #if SCANNER_ENERGY_CHECKS
        titleReadCount += 1
        #endif
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        struct Entry: Decodable {
            let id: String
            let thread_name: String
        }
        let decoder = JSONDecoder()
        var titles: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let item = try? decoder.decode(Entry.self, from: Data(line.utf8)) else { continue }
            let title = item.thread_name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { titles[item.id] = title }
        }
        if Self.fileStamp(at: url) == stamp { titleCache = (stamp, titles) }
        return titles
    }

    public static func snapshot(
        fromSessionMetaLine line: String,
        fileURL: URL,
        modificationDate: Date,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> CodexDesktopThreadSnapshot? {
        snapshot(fromSessionMetaLine: line, fileURL: fileURL, modificationDate: modificationDate,
                 now: now, timeZone: timeZone,
                 activity: activitySummary(in: fileURL, modificationDate: modificationDate))
    }

    private static func snapshot(
        fromSessionMetaLine line: String,
        fileURL: URL,
        modificationDate: Date,
        now: Date,
        timeZone: TimeZone,
        matchingID: String? = nil,
        activity: @autoclosure () -> ActivitySummary
    ) -> CodexDesktopThreadSnapshot? {
        guard let payload = supportedSessionMeta(from: line),
              let id = normalized(payload.id),
              matchingID == nil || matchingID == id else { return nil }

        let activity = activity()
        let spawnedSubagent = payload.spawnedSubagent
        let source: CodexDesktopThreadSource =
            (payload.threadSource == "subagent" || spawnedSubagent != nil)
            ? .subagent
            : .user
        let status: CodexDesktopThreadStatus
        if activity.latestTurnIsActive {
            status = .running
        } else if activity.hasExplicitCompletion {
            status = .ended
        } else {
            status = .unknown
        }
        let startedAt = activity.latestTurnStartedAt
            ?? rolloutFilenameDate(fileURL.lastPathComponent, timeZone: timeZone)
            ?? modificationDate

        return CodexDesktopThreadSnapshot(
            id: id,
            parentThreadID: normalized(payload.parentThreadID)
                ?? normalized(spawnedSubagent?.parentThreadID),
            title: displayName(
                source: source,
                cwd: payload.cwd,
                agentNickname: payload.agentNickname ?? spawnedSubagent?.agentNickname,
                agentPath: payload.agentPath ?? spawnedSubagent?.agentPath
            ),
            source: source,
            startedAt: startedAt,
            lastActiveAt: activity.lastActiveAt ?? modificationDate,
            status: status,
            createdByCLI: payload.originator == "codex-tui" && payload.source == .string("cli")
        )
    }

    public static func displayName(
        source: CodexDesktopThreadSource,
        cwd: String?,
        agentNickname: String?,
        agentPath: String?
    ) -> String {
        let workspaceName = pathComponent(cwd)
        switch source {
        case .user:
            return workspaceName ?? "Codex"
        case .subagent:
            let parts = [
                normalized(agentNickname),
                pathComponent(agentPath)
            ].compactMap { $0 }
            return parts.isEmpty
                ? (workspaceName ?? "Codex")
                : parts.joined(separator: " · ")
        }
    }

    public static func visibleSnapshots(
        _ snapshots: [CodexDesktopThreadSnapshot],
        now: Date = Date(),
        timeZone: TimeZone = .current,
        hiddenIDs: Set<String> = []
    ) -> [CodexDesktopThreadSnapshot] {
        return deduplicatedSnapshots(snapshots)
            .filter { $0.isRunning || !hiddenIDs.contains($0.id) }
            .sorted {
                if $0.isRunning != $1.isRunning {
                    return $0.isRunning
                }
                if $0.lastActiveAt != $1.lastActiveAt {
                    return $0.lastActiveAt > $1.lastActiveAt
                }
                return $0.id < $1.id
            }
            .prefix(displayLimit)
            .map { $0 }
    }

    public static func deduplicatedSnapshots(
        _ snapshots: [CodexDesktopThreadSnapshot]
    ) -> [CodexDesktopThreadSnapshot] {
        Array(snapshots.reduce(into: [String: CodexDesktopThreadSnapshot]()) { result, snapshot in
            guard let existing = result[snapshot.id], existing.lastActiveAt >= snapshot.lastActiveAt else {
                result[snapshot.id] = snapshot
                return
            }
        }.values)
    }

    private static let supportedDesktopOriginators: Set<String> = [
        "codex_work_desktop",
        "Codex Desktop"
    ]

    private struct SessionMetaEnvelope: Decodable {
        let type: String?
        let payload: Payload?

        enum SessionSource: Equatable, Decodable {
            case string(String)
            case subagentThreadSpawn(ThreadSpawn)
            case other

            struct ThreadSpawn: Equatable, Decodable {
                let parentThreadID: String?
                let agentNickname: String?
                let agentPath: String?

                enum CodingKeys: String, CodingKey {
                    case parentThreadID = "parent_thread_id"
                    case agentNickname = "agent_nickname"
                    case agentPath = "agent_path"
                }
            }

            private struct SubagentWrapper: Decodable {
                let subagent: SubagentValue?
            }

            private enum SubagentValue: Decodable {
                case threadSpawn(ThreadSpawn)
                case other

                private struct SpawnWrapper: Decodable {
                    let threadSpawn: ThreadSpawn?

                    enum CodingKeys: String, CodingKey {
                        case threadSpawn = "thread_spawn"
                    }
                }

                init(from decoder: Decoder) throws {
                    let container = try decoder.singleValueContainer()
                    if let wrapper = try? container.decode(SpawnWrapper.self),
                       let spawn = wrapper.threadSpawn {
                        self = .threadSpawn(spawn)
                    } else {
                        self = .other
                    }
                }
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let value = try? container.decode(String.self) {
                    self = .string(value)
                } else if let wrapper = try? container.decode(SubagentWrapper.self),
                          case let .threadSpawn(spawn)? = wrapper.subagent {
                    self = .subagentThreadSpawn(spawn)
                } else {
                    self = .other
                }
            }
        }

        struct Payload: Decodable {
            let originator: String?
            let threadSource: String?
            let id: String?
            let parentThreadID: String?
            let cwd: String?
            let agentNickname: String?
            let agentPath: String?
            let source: SessionSource?

            var spawnedSubagent: SessionSource.ThreadSpawn? {
                guard case let .subagentThreadSpawn(spawn)? = source else { return nil }
                return spawn
            }

            enum CodingKeys: String, CodingKey {
                case originator
                case threadSource = "thread_source"
                case id
                case parentThreadID = "parent_thread_id"
                case cwd
                case agentNickname = "agent_nickname"
                case agentPath = "agent_path"
                case source
            }
        }
    }

    private static func supportedSessionMeta(from line: String) -> SessionMetaEnvelope.Payload? {
        guard let envelope = try? JSONDecoder().decode(SessionMetaEnvelope.self,
                                                        from: Data(line.utf8)),
              envelope.type == "session_meta",
              let payload = envelope.payload,
              normalized(payload.id) != nil else { return nil }
        let isDesktopSession: Bool
        if let originator = payload.originator,
           supportedDesktopOriginators.contains(originator),
           payload.threadSource != "guardian_review" {
            switch payload.source {
            case nil, .string("vscode"), .subagentThreadSpawn:
                isDesktopSession = true
            case .string, .other:
                isDesktopSession = false
            }
        } else {
            isDesktopSession = false
        }
        let isCLISession = payload.originator == "codex-tui" && payload.source == .string("cli")
        guard isDesktopSession || isCLISession else { return nil }
        return payload
    }

    private struct ActivityEnvelope: Decodable {
        let timestamp: String?
        let payload: Payload?

        struct Payload: Decodable {
            let type: String?
            let turnID: String?
            let startedAt: Double?

            enum CodingKeys: String, CodingKey {
                case type
                case turnID = "turn_id"
                case startedAt = "started_at"
            }
        }
    }

    // A larger file can also contain edits in the middle of the old prefix.
    // Verify the source records for the saved state before replaying an append.
    private struct RecordProof: Codable, Hashable {
        let offset: UInt64
        let length: Int
        let fingerprint: Data

        init?(line: Data, start: UInt64, end: UInt64) {
            guard line.count <= 256 * 1024, line.count == end - start else { return nil }
            offset = start
            length = line.count
            fingerprint = digest(line)
        }

        func valid(through end: UInt64) -> Bool {
            offset > 0 && offset < end && (1...256 * 1024).contains(length)
                && UInt64(length) < end - offset && fingerprint.count == SHA256.Digest.byteCount
        }

        func matches(in handle: FileHandle) -> Bool {
            var bytes = Data(count: length + 2)
            return read(handle, at: offset - 1, count: length + 2, into: &bytes)
                && bytes.first == 10 && bytes.last == 10 && digest(bytes.dropFirst().dropLast()) == fingerprint
        }
    }

    private struct ActivitySummary: Codable, Equatable {
        var startProof: RecordProof?
        var completionProof: RecordProof?
        var activityProof: RecordProof?
        var records: Set<RecordProof> { Set([startProof, completionProof, activityProof].compactMap { $0 }) }

        func canReplay(in handle: FileHandle) -> Bool {
            guard activityProof != nil, latestTurnDigest == nil || startProof != nil,
                  !hasExplicitCompletion || completionProof != nil else { return false }
            return records.allSatisfy { $0.matches(in: handle) }
        }

        var latestTurnDigest: Data? = nil
        var latestTurnStartedAt: Date? = nil
        var latestTurnIsActive = false
        var hasExplicitCompletion = false
        var lastActiveAt: Date? = nil

        var valid: Bool {
            let dates = [latestTurnStartedAt, lastActiveAt].compactMap { $0 }
            guard dates.allSatisfy({ (-62_135_596_800...253_402_300_799).contains($0.timeIntervalSince1970) }),
                  !hasExplicitCompletion || lastActiveAt != nil else { return false }
            guard let latestTurnDigest else { return latestTurnStartedAt == nil && !latestTurnIsActive }
            guard let latestTurnStartedAt, let lastActiveAt else { return false }
            return latestTurnDigest.count == SHA256.Digest.byteCount && lastActiveAt >= latestTurnStartedAt
                && (latestTurnIsActive || hasExplicitCompletion)
        }
    }

    private struct FileIdentity: Hashable, Codable {
        let device: UInt64
        let inode: UInt64
    }

    private struct FileStamp: Equatable, Codable {
        let identity: FileIdentity
        let size: UInt64
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        init?(_ info: Darwin.stat) {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return nil }
            identity = FileIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: info.st_ino)
            size = UInt64(info.st_size)
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    private struct ActivityCursor {
        let offset: UInt64
        let anchor: Data
        var committed: ActivitySummary
        var visibleSummary = ActivitySummary()
        var pendingStart: UInt64
        var pendingHasMarker = false
    }

    private struct CachedSession {
        let stamp: FileStamp
        let headerHash: Int?
        let cursor: ActivityCursor?
        let snapshot: CodexDesktopThreadSnapshot?
    }

    // Persist only bounded, content-free cursors for expensive histories. A
    // checkpoint is a hint: headers, titles and the anchor itself stay on disk
    // in the original log and are read afresh before accepting any cursor.
    private struct Checkpoint: Codable {
        static let minimum: UInt64 = 4 * 1024 * 1024
        static let stride: UInt64 = 16 * 1024 * 1024
        static let capacity = 128
        static let rowLimit = 2048
        static let byteLimit = capacity * (rowLimit + 1) + 64

        let stamp: FileStamp
        let headerDigest: Data
        let anchorDigest: Data
        let committed: ActivitySummary
        let visibleSummary: ActivitySummary
        let pendingStart: UInt64
        let pendingHasMarker: Bool

        var valid: Bool {
            (Self.minimum...UInt64(Int64.max)).contains(stamp.size)
                && (0..<1_000_000_000).contains(stamp.modifiedNanos)
                && (0..<1_000_000_000).contains(stamp.changedNanos)
                && pendingStart <= stamp.size
                && (!pendingHasMarker || pendingStart < stamp.size)
                && (pendingHasMarker || visibleSummary == committed)
                && headerDigest.count == SHA256.Digest.byteCount && anchorDigest.count == SHA256.Digest.byteCount
                && committed.valid && visibleSummary.valid
                && committed.records.union(visibleSummary.records).allSatisfy { $0.valid(through: pendingStart) }
        }

        func restored(in handle: FileHandle, header: String, current: FileStamp) -> ActivityCursor? {
            guard stamp.identity == current.identity,
                  stamp == current || (current.size > stamp.size && current.size - pendingStart <= Self.stride
                    && (current.modifiedSeconds, current.modifiedNanos) >= (stamp.modifiedSeconds, stamp.modifiedNanos)
                    && (current.changedSeconds, current.changedNanos) >= (stamp.changedSeconds, stamp.changedNanos)),
                  headerDigest == digest(Data(header.utf8)),
                  let anchor = anchor(in: handle, at: stamp.size), anchor.count == anchorLength,
                  anchorDigest == digest(anchor),
                  stamp == current || committed.canReplay(in: handle) else { return nil }
            // Resume only on a real record boundary, even when a partial
            // record extends beyond the anchor at the end of the saved prefix.
            if let lastNewline = anchor.lastIndex(of: 10) {
                let trailing = anchor.distance(from: lastNewline + 1, to: anchor.endIndex)
                guard pendingStart == stamp.size - UInt64(trailing) else { return nil }
            } else if pendingStart > 0 {
                var byte: UInt8 = 0
                guard pendingStart <= stamp.size - UInt64(anchor.count),
                      pread(handle.fileDescriptor, &byte, 1, off_t(pendingStart - 1)) == 1, byte == 10
                else { return nil }
            }
            return ActivityCursor(offset: stamp.size, anchor: anchor, committed: committed,
                                  visibleSummary: visibleSummary, pendingStart: pendingStart,
                                  pendingHasMarker: pendingHasMarker)
        }

        // Checksum the complete versioned payload before decoding. Split with a
        // bound so a malformed stream cannot allocate an unbounded record list.
        static func load(from url: URL) -> [FileIdentity: Self] {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return [:] }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            guard let stamp = fileStamp(for: handle), stamp.size <= byteLimit,
                  let data = try? handle.read(upToCount: Int(stamp.size)), data.count == stamp.size,
                  data.count > SHA256.Digest.byteCount else { return [:] }
            let payload = data.dropFirst(SHA256.Digest.byteCount)
            guard digest(payload) == data.prefix(SHA256.Digest.byteCount) else { return [:] }
            let rows = payload.split(separator: 10, maxSplits: capacity + 1, omittingEmptySubsequences: false)
            guard rows.count <= capacity + 1, rows.first == Data("v2".utf8) else { return [:] }
            let decoder = JSONDecoder()
            var result = [FileIdentity: Self]()
            for row in rows.dropFirst() {
                guard row.count <= rowLimit, let item = try? decoder.decode(Self.self, from: row),
                      item.valid, result.updateValue(item, forKey: item.stamp.identity) == nil
                else { return [:] }
            }
            return result
        }
    }

    private static func digest(_ bytes: Data) -> Data {
        Data(SHA256.hash(data: bytes))
    }

    private static func turnDigest(_ id: String) -> Data {
        // Swift String equality treats canonically equivalent turn IDs as equal.
        digest(Data(id.precomposedStringWithCanonicalMapping.utf8))
    }

    private func stageCheckpoint(for stamp: FileStamp, header: String, cursor: ActivityCursor, cold: Bool) {
        guard stamp.size >= Checkpoint.minimum, cursor.anchor.count == Self.anchorLength else { return }
        let old = checkpoints[stamp.identity]
        if let old, !cold, stamp.size >= old.stamp.size,
           stamp.size - old.stamp.size < Checkpoint.stride {
            // Completing a giant pending record may otherwise re-project the
            // entire record on every launch after a tiny final append.
            guard old.pendingHasMarker, old.stamp.size - old.pendingStart >= Checkpoint.minimum,
                  cursor.pendingStart > old.pendingStart else { return }
        }
        let item = Checkpoint(stamp: stamp, headerDigest: Self.digest(Data(header.utf8)),
                              anchorDigest: Self.digest(cursor.anchor), committed: cursor.committed,
                              visibleSummary: cursor.visibleSummary, pendingStart: cursor.pendingStart,
                              pendingHasMarker: cursor.pendingHasMarker)
        guard item.valid else { return }
        if old == nil, checkpoints.count == Checkpoint.capacity,
           let smallest = checkpoints.values.min(by: { $0.stamp.size < $1.stamp.size }) {
            guard stamp.size > smallest.stamp.size else { return }
            checkpoints.removeValue(forKey: smallest.stamp.identity)
        }
        checkpoints[stamp.identity] = item
        checkpointsDirty = true
    }

    private func flushCheckpoints() {
        guard checkpointsDirty, let checkpointURL else { return }
        checkpointsDirty = false
        let encoder = JSONEncoder()
        var payload = Data("v2".utf8)
        for item in checkpoints.values {
            guard let row = try? encoder.encode(item), row.count <= Checkpoint.rowLimit else { return }
            payload.append(10)
            payload.append(row)
        }
        do {
            try FileManager.default.createDirectory(at: checkpointURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try (Self.digest(payload) + payload).write(to: checkpointURL, options: .atomic)
            #if SCANNER_ENERGY_CHECKS
            checkpointWriteCount += 1
            #endif
        } catch {
            // The next substantial change may retry; never block normal scans on cache availability.
        }
    }

    private static let anchorLength = 128

    private static func fileStamp(at url: URL) -> FileStamp? {
        var info = Darwin.stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileStamp(info)
    }

    private static func fileStamp(for handle: FileHandle) -> FileStamp? {
        var info = Darwin.stat()
        guard Darwin.fstat(handle.fileDescriptor, &info) == 0 else { return nil }
        return FileStamp(info)
    }

    private static func anchor(in handle: FileHandle, at offset: UInt64) -> Data? {
        let count = min(UInt64(anchorLength), offset)
        do {
            try handle.seek(toOffset: offset - count)
            return try handle.read(upToCount: Int(count))
        } catch {
            return nil
        }
    }

    private static func matchesAnchor(_ cursor: ActivityCursor, in handle: FileHandle) -> Bool {
        anchor(in: handle, at: cursor.offset) == cursor.anchor
    }

    // Look for a lifecycle string before copying or decoding a JSON line. The
    // small overlap catches even a marker split across two reads or two polls.
    private static let markers = ["\"task_started\"", "\"task_complete\"", "\"turn_aborted\""].map { Data($0.utf8) }
    private static let overlap = markers.map(\.count).max()! - 1

    private static func containsMarker(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress, memchr(base, 34, bytes.count) != nil else { return false }
        return markers.contains { marker in
            marker.withUnsafeBytes { memmem(base, bytes.count, $0.baseAddress!, $0.count) != nil }
        }
    }

    private static func newlineIndices(_ bytes: UnsafeRawBufferPointer, count: Int) -> [Int] {
        guard let base = bytes.baseAddress else { return [] }
        var indices: [Int] = []
        var start = 0
        while start < count, let match = memchr(base + start, 10, count - start) {
            let index = base.distance(to: UnsafeRawPointer(match))
            indices.append(index)
            start = index + 1
        }
        return indices
    }

    // FileHandle's bridged buffers can survive until the surrounding dispatch
    // work item ends. Reuse a single buffer even on a multi-GB cold scan.
    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int, into data: inout Data) -> Bool {
        data.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress, count <= bytes.count else { return false }
            var done = 0
            while done < count {
                let n = pread(handle.fileDescriptor, base + done, count - done, off_t(offset) + off_t(done))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                done += n
            }
            return true
        }
    }

    // A tool result may contain a literal lifecycle marker. Project giant
    // candidates a chunk at a time: the envelope has only small scalar fields,
    // but its ignored strings (images or final messages) can be many MiB.
    // Leave escaped quotes and all JSON structure for JSONDecoder to validate.
    private static func projectedRecord(in handle: FileHandle, start: UInt64, end: UInt64) -> Data? {
        var buffer = Data(count: 64 * 1024)
        var result = Data()
        var position = start
        var stringStart: Int?
        var escaped = false
        var omittingString = false
        while position < end {
            let count = Int(min(end - position, UInt64(buffer.count)))
            guard read(handle, at: position, count: count, into: &buffer) else { return nil }
            position += UInt64(count)
            buffer.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for byte in bytes.prefix(count) {
                    if !omittingString { result.append(byte) }
                    if escaped {
                        escaped = false
                    } else if byte == 92 && stringStart != nil {
                        escaped = true
                    } else if byte == 34 {
                        if stringStart != nil {
                            if omittingString { result.append(34) }
                            stringStart = nil
                            omittingString = false
                        } else {
                            stringStart = result.count
                        }
                    }
                    if let from = stringStart, !omittingString && result.count - from > 16 * 1024 {
                        result.removeSubrange(from...)
                        result.append(contentsOf: "<large string>".utf8)
                        omittingString = true
                    }
                }
            }
            // Bound structured garbage too. An oversized malformed candidate
            // must never become a reason to re-read older history.
            if result.count > 1024 * 1024 { return Data() }
        }
        return result
    }

    // Reverse only the new range, stopping at the last *committed* start.
    // Keep offsets across blocks, never concatenate blocks or retain noise.
    // A complete JSON object without a newline is visible but can still change.
    private static func readActivity(in handle: FileHandle, through size: UInt64,
                                     after previous: ActivityCursor?, modificationDate: Date,
                                     trackRecords: Bool = false) -> ActivityCursor? {
        guard let anchor = anchor(in: handle, at: size) else { return nil }
        let pendingStart = previous?.pendingStart ?? 0
        let offset = previous?.offset ?? 0
        let lowerBound = offset - min(offset - pendingStart, UInt64(overlap))
        var cursor = ActivityCursor(offset: size, anchor: anchor,
                                    committed: previous?.committed ?? ActivitySummary(), pendingStart: size)
        var blockEnd = size
        var lineEnd = size
        var hasMarker = false
        var tail: ActivityEnvelope?
        var events: [(ActivityEnvelope, RecordProof?)] = []
        var foundStart = false
        let decoder = JSONDecoder()
        let capacity = Int(min(256 * 1024, size - lowerBound))
        var block = Data(count: capacity + overlap)
        blockLoop: while blockEnd > lowerBound {
            let length = Int(min(UInt64(capacity), blockEnd - lowerBound))
            let start = blockEnd - UInt64(length)
            let count = length + Int(min(UInt64(overlap), size - blockEnd))
            guard read(handle, at: start, count: count, into: &block) else { return nil }
            let newlines = block.withUnsafeBytes { newlineIndices($0, count: length) }
            var right = length
            for index in newlines.reversed() + [-1] {
                let left = index + 1
                if !hasMarker && left < right {
                    let upper = right == length ? count : right
                    hasMarker = block.withUnsafeBytes {
                        containsMarker(UnsafeRawBufferPointer(rebasing: $0[left..<upper]))
                    }
                }
                if index < 0 && start > lowerBound { break } // preceding block owns the line
                let lineStart = index < 0 ? pendingStart : start + UInt64(left)
                if index < 0 && previous?.pendingHasMarker == true { hasMarker = true }
                if lineEnd == size {
                    cursor.pendingStart = lineStart
                    cursor.pendingHasMarker = hasMarker
                }
                // A partial JSON string cannot be a visible lifecycle event.
                // Avoid re-reading that string as each piece arrives.
                if lineEnd == size, hasMarker,
                   let last = anchor.last(where: { $0 > 32 }), last != 125 {
                    hasMarker = false
                }
                if hasMarker {
                    let line: Data
                    if lineStart >= start && lineEnd <= blockEnd {
                        line = block[Int(lineStart - start)..<Int(lineEnd - start)]
                    } else if lineEnd - lineStart > 256 * 1024 {
                        guard let record = projectedRecord(in: handle, start: lineStart, end: lineEnd) else {
                            return nil
                        }
                        line = record
                    } else {
                        let bytes = Int(lineEnd - lineStart)
                        var record = Data(count: bytes)
                        guard read(handle, at: lineStart, count: bytes, into: &record) else { return nil }
                        line = record
                    }
                    if let event = try? decoder.decode(ActivityEnvelope.self, from: line),
                       let type = event.payload?.type,
                       type == "task_started" || type == "task_complete" || type == "turn_aborted" {
                        if lineEnd == size {
                            tail = event
                        } else {
                            let proof = trackRecords ? RecordProof(line: line, start: lineStart, end: lineEnd) : nil
                            events.append((event, proof))
                            // Preserve the maximum timestamp in the original
                            // 512 KiB tail, even if a newer turn's clock went back.
                            if type == "task_started", normalized(event.payload?.turnID) != nil {
                                foundStart = true
                                if previous == nil, size - lineStart >= 512 * 1024 { break blockLoop }
                            }
                        }
                    }
                }
                hasMarker = false
                right = index
                lineEnd = lineStart == 0 ? 0 : lineStart - 1
            }
            blockEnd = start
            if previous == nil && foundStart && size - blockEnd >= 512 * 1024 { break }
        }
        for (event, proof) in events.reversed() {
            fold(event, into: &cursor.committed, modificationDate: modificationDate, proof: proof)
        }
        cursor.visibleSummary = cursor.committed
        if let tail { fold(tail, into: &cursor.visibleSummary, modificationDate: modificationDate) }
        return cursor
    }

    private static func activitySummary(
        in url: URL,
        modificationDate: Date
    ) -> ActivitySummary {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let stamp = fileStamp(for: handle) else {
            return ActivitySummary(lastActiveAt: modificationDate)
        }
        defer { try? handle.close() }
        return readActivity(in: handle, through: stamp.size, after: nil,
                                  modificationDate: modificationDate)?.visibleSummary
            ?? ActivitySummary(lastActiveAt: modificationDate)
    }

    private static func fold(_ event: ActivityEnvelope, into summary: inout ActivitySummary,
                             modificationDate: Date, proof: RecordProof? = nil) {
        guard let payload = event.payload, let type = payload.type else { return }
        let eventDate: Date
        if type == "task_started", let startedAt = payload.startedAt {
            eventDate = Date(timeIntervalSince1970: startedAt)
        } else {
            eventDate = event.timestamp.flatMap(isoDate) ?? modificationDate
        }
        if summary.lastActiveAt == nil || eventDate > summary.lastActiveAt! {
            summary.lastActiveAt = eventDate
            summary.activityProof = proof
        }
        switch type {
        case "task_started":
            guard let turnID = payload.turnID else { return }
            summary.startProof = proof
            summary.completionProof = nil
            summary.hasExplicitCompletion = false
            summary.latestTurnDigest = turnDigest(turnID)
            summary.latestTurnStartedAt = eventDate
            summary.latestTurnIsActive = true
        case "task_complete", "turn_aborted":
            let matches = payload.turnID == nil || payload.turnID.map(turnDigest) == summary.latestTurnDigest
            if matches || summary.latestTurnIsActive { summary.completionProof = proof }
            guard matches else { return }
            summary.latestTurnIsActive = false
            summary.hasExplicitCompletion = true
        default:
            break
        }
    }

    private static func isoDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
            ?? ISO8601DateFormatter().date(from: value)
    }

    private static func firstLine(in url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        return firstLine(in: handle)
    }

    private static func firstLine(in handle: FileHandle) -> String? {
        do {
            try handle.seek(toOffset: 0)
        } catch {
            return nil
        }
        var line = Data()
        while line.count < 256 * 1024 {
            guard
                let chunk = try? handle.read(upToCount: 4 * 1024),
                !chunk.isEmpty
            else {
                break
            }
            if let newlineIndex = chunk.firstIndex(of: 0x0A) {
                line.append(chunk.prefix(upTo: newlineIndex))
                break
            }
            line.append(chunk)
        }
        guard !line.isEmpty else {
            return nil
        }
        return String(decoding: line, as: UTF8.self)
            .trimmingCharacters(in: .newlines)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func pathComponent(_ value: String?) -> String? {
        guard let value = normalized(value) else {
            return nil
        }
        let component = URL(fileURLWithPath: value)
            .standardizedFileURL
            .lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return component.isEmpty || component == "/" ? nil : component
    }

    private static func rolloutFilenameDate(
        _ filename: String,
        timeZone: TimeZone
    ) -> Date? {
        let name = URL(fileURLWithPath: filename)
            .deletingPathExtension()
            .lastPathComponent
        guard name.hasPrefix("rollout-"), name.count >= 27 else {
            return nil
        }
        let start = name.index(name.startIndex, offsetBy: 8)
        let end = name.index(start, offsetBy: 19)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return formatter.date(from: String(name[start..<end]))
    }
}

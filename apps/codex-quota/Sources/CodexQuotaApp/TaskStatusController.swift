import CodexQuotaCore
import AppKit
import Foundation
import Darwin

@MainActor
final class TaskStatusController {
    struct Result {
        let tasks: [TaskStatusSnapshot]
        let desktopThreads: [CodexDesktopThreadSnapshot]
        let desktopThreadGroups: [CodexDesktopThreadGroup]
        let cliProcesses: [String: CodexCLIProcess]
        let hasRunningTasks: Bool
        let hasCompletedTasks: Bool
        let completedTasks: [TaskStatusSnapshot]
    }

    private let parsers: [TaskStatusParser]
    private let desktopSessionScanner: CodexDesktopSessionScanner
    private let store: TaskStatusStore
    private let queue = DispatchQueue(
        label: "CodexQuota.taskStatus",
        qos: .utility,
        autoreleaseFrequency: .workItem
    )
    private var pendingClear: (@MainActor (Result) -> Void)?
    private var pendingArchive: (@MainActor (Result) -> Void)?
    private var isChecking = false {
        didSet {
            guard !isChecking else { return }
            if let pending = pendingArchive {
                pendingArchive = nil
                DispatchQueue.main.async { [weak self] in self?.archiveCompletedTasks(completion: pending) }
            } else if let pending = pendingClear {
                pendingClear = nil
                DispatchQueue.main.async { [weak self] in self?.clearEndedDesktopThreads(completion: pending) }
            }
        }
    }
    private var invalidated = false

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        defaults: UserDefaults = .standard
    ) {
        let tasksDirectories: [URL]
        if
            let override = environment["CODEX_QUOTA_TASKS_DIR"]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
            !override.isEmpty
        {
            tasksDirectories = [
                URL(fileURLWithPath: override, isDirectory: true)
                    .standardizedFileURL
            ]
        } else {
            // The workspace that hosts `.codex-tasks`, relative to the current home folder so the
            // same build finds it on any Mac and account.
            let workspaceDirectory = homeDirectory.appendingPathComponent(
                "Projects/codex助手",
                isDirectory: true
            )
            let appsDirectory = workspaceDirectory.appendingPathComponent(
                "apps",
                isDirectory: true
            )
            let appTasksDirectories = (try? FileManager.default
                .contentsOfDirectory(
                    at: appsDirectory,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ))?
                .filter {
                    (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?
                        .isDirectory == true
                }
                .map {
                    $0.appendingPathComponent(
                        ".codex-tasks",
                        isDirectory: true
                    )
                }
                .filter { Self.directoryExists(at: $0) }
                ?? []
            tasksDirectories = [
                workspaceDirectory.appendingPathComponent(
                    ".codex-tasks",
                    isDirectory: true
                )
            ].filter(Self.directoryExists(at:)) + appTasksDirectories
        }
        parsers = tasksDirectories.map { tasksDirectory in
            TaskStatusParser(
                tasksDirectory: tasksDirectory,
                workingDirectory: tasksDirectory.deletingLastPathComponent(),
                codexSessionsDirectory: homeDirectory.appendingPathComponent(
                    ".codex/sessions",
                    isDirectory: true
                )
            )
        }
        desktopSessionScanner = CodexDesktopSessionScanner(
            sessionsDirectory: homeDirectory.appendingPathComponent(
                ".codex/sessions",
                isDirectory: true
            ),
            checkpointURL: homeDirectory.appendingPathComponent(
                "Library/Caches/local.openclaw.codexquota/SessionScan/cursors-v1"
            )
        )
        store = TaskStatusStore(defaults: defaults)
    }

    /// 应用「清理已完成」隐藏集合；被隐藏的线程若重新活跃则从集合移除（恢复显示）。
    private func restoreActiveThreads(
        _ snapshots: [CodexDesktopThreadSnapshot]
    ) {
        var hidden = store.hiddenDesktopThreadIDs
        let runningHidden = snapshots
            .filter { $0.isRunning && hidden.contains($0.id) }
            .map(\.id)
        if !runningHidden.isEmpty {
            hidden.subtract(runningHidden)
            store.hiddenDesktopThreadIDs = hidden
        }
    }

    private func desktopThreadGroups(
        _ snapshots: [CodexDesktopThreadSnapshot]
    ) -> [CodexDesktopThreadGroup] {
        restoreActiveThreads(snapshots)
        // All callers scan the entire history off the main thread. The tree indexes
        // this full set and groups missing parents without additional disk reads.
        return CodexDesktopThreadTree.groups(
            candidates: snapshots,
            hiddenIDs: store.hiddenDesktopThreadIDs
        )
    }

    func clearEndedDesktopThreads(
        completion: @escaping @MainActor (Result) -> Void
    ) {
        guard !invalidated else { return }
        guard !isChecking else {
            pendingClear = completion
            return
        }
        isChecking = true
        let parsers = parsers
        let desktopSessionScanner = desktopSessionScanner
        queue.async { [weak self] in
            let tasks = TaskStatusSnapshotMerger.merge(parsers.map { parser in autoreleasepool { parser.snapshots() } })
            let ownership = autoreleasepool { Self.sessionOwnership() }
            let snapshots = desktopSessionScanner.candidateSnapshots(since: .distantPast).map {
                $0.reconcilingOwner(isOwned: ownership.owned.contains($0.id))
            }
            let cliProcesses = ownership.cli
            DispatchQueue.main.async { [weak self] in
                guard let self, !invalidated else {
                    return
                }
                restoreActiveThreads(snapshots)
                let hiddenIDs = CodexDesktopThreadTree.clearableThreadIDs(
                    in: snapshots,
                    hiddenIDs: store.hiddenDesktopThreadIDs
                )
                store.hiddenDesktopThreadIDs = store.hiddenDesktopThreadIDs.union(hiddenIDs)
                isChecking = false
                // Only the normal poll dispatches scheduler notifications.
                // A session-only clear must leave its notification state untouched.
                completion(
                    Result(
                        tasks: tasks,
                        desktopThreads: snapshots,
                        desktopThreadGroups: desktopThreadGroups(snapshots),
                        cliProcesses: cliProcesses,
                        hasRunningTasks: Self.hasRunningTasks(
                            tasks: tasks, desktopThreads: snapshots, cliProcesses: cliProcesses
                        ),
                        hasCompletedTasks: tasks.contains {
                            $0.status.isClearable
                        },
                        completedTasks: []
                    )
                )
            }
        }
    }

    func check(completion: @escaping @MainActor (Result) -> Void) {
        guard !invalidated, !isChecking else {
            return
        }
        isChecking = true
        let parsers = parsers
        let desktopSessionScanner = desktopSessionScanner
        queue.async { [weak self] in
            let tasks = TaskStatusSnapshotMerger.merge(
                parsers.map { parser in autoreleasepool { parser.snapshots() } }
            )
            let ownership = autoreleasepool { Self.sessionOwnership() }
            let desktopSnapshots = desktopSessionScanner.candidateSnapshots(since: .distantPast).map {
                $0.reconcilingOwner(isOwned: ownership.owned.contains($0.id))
            }
            let cliProcesses = ownership.cli
            DispatchQueue.main.async { [weak self] in
                guard let self, !invalidated else {
                    return
                }
                isChecking = false
                let detection = detectCompletion(tasks)
                completion(
                    Result(
                        tasks: tasks,
                        desktopThreads: desktopSnapshots,
                        desktopThreadGroups: desktopThreadGroups(desktopSnapshots),
                        cliProcesses: cliProcesses,
                        hasRunningTasks: Self.hasRunningTasks(
                            tasks: tasks, desktopThreads: desktopSnapshots, cliProcesses: cliProcesses
                        ),
                        hasCompletedTasks: tasks.contains {
                            $0.status.isClearable
                        },
                        completedTasks: detection.completedTasks
                    )
                )
            }
        }
    }

    func archiveCompletedTasks(
        completion: @escaping @MainActor (Result) -> Void
    ) {
        guard !invalidated else { return }
        guard !isChecking else { pendingArchive = completion; return }
        isChecking = true
        let parsers = parsers
        let desktopSessionScanner = desktopSessionScanner
        queue.async { [weak self] in
            for parser in parsers {
                TaskArchive.archiveCompletedRecords(
                    in: parser.tasksDirectory,
                    snapshots: parser.snapshots(),
                    timeZone: parser.timeZone
                )
            }
            let tasks = TaskStatusSnapshotMerger.merge(
                parsers.map { parser in autoreleasepool { parser.snapshots() } }
            )
            let ownership = autoreleasepool { Self.sessionOwnership() }
            let desktopSnapshots = desktopSessionScanner.candidateSnapshots(since: .distantPast).map {
                $0.reconcilingOwner(isOwned: ownership.owned.contains($0.id))
            }
            let cliProcesses = ownership.cli
            DispatchQueue.main.async { [weak self] in
                guard let self, !invalidated else {
                    return
                }
                isChecking = false
                let detection = detectCompletion(tasks)
                completion(
                    Result(
                        tasks: tasks,
                        desktopThreads: desktopSnapshots,
                        desktopThreadGroups: desktopThreadGroups(desktopSnapshots),
                        cliProcesses: cliProcesses,
                        hasRunningTasks: Self.hasRunningTasks(
                            tasks: tasks, desktopThreads: desktopSnapshots, cliProcesses: cliProcesses
                        ),
                        hasCompletedTasks: tasks.contains {
                            $0.status.isClearable
                        },
                        completedTasks: detection.completedTasks
                    )
                )
            }
        }
    }

    func archiveTask(
        _ task: TaskStatusSnapshot,
        completion: @escaping @MainActor (Result) -> Void
    ) {
        guard !invalidated, !isChecking, task.status.isTerminal else {
            return
        }
        isChecking = true
        let parsers = parsers
        let desktopSessionScanner = desktopSessionScanner
        queue.async { [weak self] in
            for parser in parsers {
                guard
                    let currentTask = parser.snapshots().first(
                        where: { $0.id == task.id }
                    ),
                    currentTask.status.isTerminal
                else {
                    continue
                }
                let archived = TaskArchive.archiveRecord(
                    id: task.id,
                    in: parser.tasksDirectory
                )
                if
                    !archived,
                    task.id.hasPrefix("session-"),
                    let sessionUUID = currentTask.sessionUUID,
                    sessionUUID == task.sessionUUID,
                    currentTask.startedAt == task.startedAt
                {
                    _ = TaskArchive.removeSessionEntry(
                        sessionUUID: sessionUUID,
                        startedAt: currentTask.startedAt,
                        in: parser.tasksDirectory,
                        timeZone: parser.timeZone
                    )
                }
            }
            let tasks = TaskStatusSnapshotMerger.merge(
                parsers.map { parser in autoreleasepool { parser.snapshots() } }
            )
            let ownership = autoreleasepool { Self.sessionOwnership() }
            let desktopSnapshots = desktopSessionScanner.candidateSnapshots(since: .distantPast).map {
                $0.reconcilingOwner(isOwned: ownership.owned.contains($0.id))
            }
            let cliProcesses = ownership.cli
            DispatchQueue.main.async { [weak self] in
                guard let self, !invalidated else {
                    return
                }
                isChecking = false
                let detection = detectCompletion(tasks)
                completion(
                    Result(
                        tasks: tasks,
                        desktopThreads: desktopSnapshots,
                        desktopThreadGroups: desktopThreadGroups(desktopSnapshots),
                        cliProcesses: cliProcesses,
                        hasRunningTasks: Self.hasRunningTasks(
                            tasks: tasks, desktopThreads: desktopSnapshots, cliProcesses: cliProcesses
                        ),
                        hasCompletedTasks: tasks.contains {
                            $0.status.isClearable
                        },
                        completedTasks: detection.completedTasks
                    )
                )
            }
        }
    }

    // A new scan timestamp matters for late-arriving historical files but
    // should not cause a preferences write on every idle tick. Persist every
    // real transition immediately, and flush the timestamp alone on quit or
    // after five minutes. A changed external baseline always takes priority.
    private var deferredScan: (baseline: TaskNotificationState, latest: TaskNotificationState)?

    func detectCompletion(_ tasks: [TaskStatusSnapshot], now: Date = Date()) -> TaskCompletionDetection {
        let durable = store.notificationState
        let last = deferredScan?.baseline == durable ? deferredScan?.latest ?? durable : durable
        let result = TaskCompletionDetector.evaluate(tasks, state: last, now: now)
        if let durable,
           durable.unfinishedSessionUUIDs == result.state.unfinishedSessionUUIDs,
           durable.notifiedSessionUUIDs == result.state.notifiedSessionUUIDs,
           (0..<300).contains(now.timeIntervalSince(durable.lastScannedAt)) {
            deferredScan = (durable, result.state)
        } else {
            store.notificationState = result.state
            deferredScan = nil
        }
        return result
    }

    func invalidate() {
        if let pending = deferredScan, store.notificationState == pending.baseline {
            store.notificationState = pending.latest
        }
        deferredScan = nil
        invalidated = true
        pendingClear = nil
    }

    nonisolated static func cliProcesses() -> [String: CodexCLIProcess] {
        sessionOwnership().cli
    }

    nonisolated private static func lockCandidatePIDs() -> ArraySlice<pid_t>? {
        // A process name or a previous holder cannot prove current ownership.
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        guard count > 0, count < pids.count else { return nil }
        return pids.prefix(count)
    }

    // Darwin libproc is also used by the sleep helper. Its SDK interfaces can
    // change, so only accept a complete, unambiguous set of descriptor matches.
    // Query metadata once for all locks, never paths or arguments of other apps.
    nonisolated private static func descriptorOwners(
        _ locks: [URL], processes: ArraySlice<pid_t>
    ) -> [String: Int]? {
        struct Identity: Hashable {
            let device: UInt32
            let inode: UInt64
        }
        func identity(_ url: URL) -> Identity? {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == getuid(), info.st_nlink == 1, info.st_size == 0 else { return nil }
            return Identity(device: UInt32(bitPattern: info.st_dev), inode: info.st_ino)
        }
        var targets: [Identity: URL] = [:]
        for lock in locks {
            guard let key = identity(lock), targets[key] == nil else { return nil }
            targets[key] = lock
        }
        // A full list may be truncated, so defer the entire poll to lsof.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 8192)
        let stride = MemoryLayout<proc_fdinfo>.stride
        let capacity = Int32(descriptors.count * stride)
        var node = vnode_fdinfo()
        let nodeSize = Int32(MemoryLayout<vnode_fdinfo>.size)
        var owners: [Identity: Int] = [:]
        for pid in processes where pid > 0 {
            errno = 0
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, capacity)
            // Like lsof, skip processes we cannot see and those that have exited.
            if bytes <= 0 && (errno == EPERM || errno == ESRCH) { continue }
            guard bytes >= 0, bytes < capacity, Int(bytes) % stride == 0,
                  bytes > 0 || errno == 0 else { return nil }
            // lsof -X also sees file ports. Leave such cases to the system tool.
            errno = 0
            guard proc_pidinfo(pid, PROC_PIDLISTFILEPORTS, 0, nil, 0) == 0, errno == 0 else { return nil }
            for fd in descriptors.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
                errno = 0
                let size = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEINFO, &node, nodeSize)
                if size <= 0 && (errno == EPERM || errno == ESRCH || errno == EBADF) { continue }
                guard size == nodeSize else { return nil }
                let file = node.pvi.vi_stat
                let key = Identity(device: file.vst_dev, inode: file.vst_ino)
                guard targets[key] != nil else { continue }
                if let other = owners[key], other != Int(pid) { return nil }
                owners[key] = Int(pid)
            }
        }
        guard owners.count == targets.count else { return nil }
        var result: [String: Int] = [:]
        for (key, lock) in targets {
            guard identity(lock) == key else { return nil }
            result[lock.deletingPathExtension().lastPathComponent] = owners[key]
        }
        return result
    }

    // The CLI parser rejects ps tty == "??". Only bypass ps when every
    // descriptor owner still exists and Darwin confirms there is no terminal.
    nonisolated static func isLiveWithoutTerminal(_ info: proc_bsdinfo, pid: pid_t) -> Bool {
        let disallowed = UInt32(PROC_FLAG_INEXIT | PROC_FLAG_CTTY | PROC_FLAG_CONTROLT)
        return pid > 0 && info.pbi_pid == UInt32(pid) && info.pbi_uid == getuid()
            && (info.pbi_status == SRUN || info.pbi_status == SSLEEP)
            && info.pbi_flags & disallowed == 0
            && info.e_tdev == UInt32.max && info.e_tpgid == 0 // Darwin NODEV is (dev_t)-1.
    }

    nonisolated private static func confirmedWithoutTerminal(_ owner: Int) -> Bool {
        guard let pid = pid_t(exactly: owner), pid > 0 else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size
            && isLiveWithoutTerminal(info, pid: pid)
    }

    nonisolated static func sessionOwnership(
        in locks: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/thread-writer-locks", isDirectory: true),
        processes: @autoclosure () -> ArraySlice<pid_t>? = lockCandidatePIDs(),
        run override: ((String, [String], Bool) -> String?)? = nil
    ) -> (cli: [String: CodexCLIProcess], owned: Set<String>) {
        let run = override ?? processOutput
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let lockURLs = ((try? FileManager.default.contentsOfDirectory(at: locks, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.pathExtension == "lock" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
        guard !lockURLs.isEmpty else { return ([:], []) }
        // Darwin lsof -X skips mapped images and directories. Codex holds its empty
        // lock files by descriptor. Keep the full lookup for any unfamiliar format.
        let emptyFiles = lockURLs.allSatisfy { url in
            guard let info = try? url.resourceValues(forKeys: keys) else { return false }
            return info.isRegularFile == true && info.fileSize == 0
        }
        if emptyFiles, let pids = processes(), let owners = descriptorOwners(lockURLs, processes: pids) {
            if override == nil, !owners.isEmpty, Set(owners.values).allSatisfy(confirmedWithoutTerminal) {
                return ([:], Set(owners.keys))
            }
            return classifyOwners(owners, run: run)
        }
        let arguments = ["-Fpn"] + lockURLs.map(\.path)
        // -V emits a diagnostic on stdout even when no files have holders. An
        // empty response (e.g. unsupported option) falls back to the original scan.
        var listing = emptyFiles ? run("/usr/sbin/lsof", ["-X", "-V"] + arguments, true) : nil
        if listing?.isEmpty ?? true { listing = run("/usr/sbin/lsof", arguments, true) }
        guard let lsof = listing else { return ([:], []) }
        var pid = 0
        var owners: [String: Int] = [:]
        for line in lsof.split(separator: "\n") {
            if line.first == "p" { pid = Int(line.dropFirst()) ?? 0 }
            if line.first == "n", pid > 0 {
                let path = String(line.dropFirst())
                let id = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if UUID(uuidString: id) != nil { owners[id] = pid }
            }
        }
        return classifyOwners(owners, run: run)
    }

    nonisolated private static func classifyOwners(
        _ owners: [String: Int], run: (String, [String], Bool) -> String?
    ) -> (cli: [String: CodexCLIProcess], owned: Set<String>) {
        let pids = Array(Set(owners.values))
        guard !pids.isEmpty,
              let ps = run("/bin/ps", ["-o", "pid=,tty=,comm=,args=", "-p", pids.map(String.init).joined(separator: ",")], false)
        else { return ([:], []) }
        let cli = CodexCLIProcess.sessions(owners: owners, processList: ps)
        return (cli, Set(owners.keys))
    }

    /// Shared by the local session scanners.
    nonisolated static func processOutput(_ executable: String, _ arguments: [String], allowPartial: Bool = false) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            // Read before waiting: output larger than the pipe buffer would otherwise block
            // the child forever (for example `ps -axo` listing every process).
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 || allowPartial else { return nil }
            return String(decoding: output, as: UTF8.self)
        } catch { return nil }
    }


    nonisolated static func codexExecutableURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL? {
        let homeDirectory: URL
        if let home = environment["HOME"], !home.isEmpty {
            homeDirectory = URL(fileURLWithPath: home, isDirectory: true)
        } else {
            homeDirectory = fileManager.homeDirectoryForCurrentUser
        }

        var candidates: [URL] = []
        if let override = environment["CODEX_PATH"], !override.isEmpty {
            candidates.append(URL(fileURLWithPath: override))
        }
        candidates += [
            // ChatGPT 26.924 moved the CLI into a nested app; its bin/codex wrapper only execs this.
            URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
            URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex"),
            URL(fileURLWithPath: "/Applications/Codex.app/Contents/Resources/codex"),
            homeDirectory.appendingPathComponent(".local/bin/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex")
        ]
        if let path = environment["PATH"] {
            candidates += path.split(
                separator: ":",
                omittingEmptySubsequences: false
            ).map { directory in
                URL(
                    fileURLWithPath: directory.isEmpty ? "." : String(directory),
                    isDirectory: true
                ).appendingPathComponent("codex")
            }
        }
        return candidates.first {
            fileManager.isExecutableFile(atPath: $0.path)
        }
    }

    static func hasRunningTasks(
        tasks: [TaskStatusSnapshot], desktopThreads: [CodexDesktopThreadSnapshot],
        cliProcesses: [String: CodexCLIProcess],
        launchDate: @MainActor () -> Date? = codexDesktopLaunchDate
    ) -> Bool {
        let activeDesktop = desktopThreads.filter { $0.isRunning && cliProcesses[$0.id] == nil }
        let needsLaunchDate = !activeDesktop.isEmpty && !tasks.contains { $0.status == .running }
        return TaskSleepActivity.hasRunningTasks(
            cliTasks: tasks, desktopThreads: activeDesktop,
            codexDesktopLaunchDate: needsLaunchDate ? launchDate() : nil
        )
    }

    private static func codexDesktopLaunchDate() -> Date? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
            .compactMap(\.launchDate)
            .max()
    }

    private static func directoryExists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(
            atPath: url.path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
    }
}

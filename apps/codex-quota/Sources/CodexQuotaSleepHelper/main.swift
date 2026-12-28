import CodexQuotaCore
import Darwin
import Foundation

private enum Configuration {
    static let label = "local.openclaw.codexquota.sleephelper"
    static let root = "/Library/Application Support/CodexQuotaSleep"
    static let helper = root + "/CodexQuotaSleepHelper"
    static let daemon = "/Library/LaunchDaemons/" + label + ".plist"
    static let journal = root + "/active-lease"
    // Leave room for timer coalescing inside the original two-second poll.
    static let interval: TimeInterval = 1.85
    static let tolerance: TimeInterval = 0.1
}

private struct Journal {
    let uid: UInt32
    let restoreSleepDisabled: Bool

    init(uid: UInt32, restoreSleepDisabled: Bool) {
        self.uid = uid
        self.restoreSleepDisabled = restoreSleepDisabled
    }

    init?(_ data: Data) {
        guard
            data.count <= 32,
            let text = String(data: data, encoding: .utf8),
            let match = text.wholeMatch(of: /^(\d+)\n([01])\n$/),
            let uid = UInt32(match.1),
            let restore = Int(match.2)
        else { return nil }
        self.uid = uid
        restoreSleepDisabled = restore == 1
    }

    var data: Data {
        Data("\(uid)\n\(restoreSleepDisabled ? 1 : 0)\n".utf8)
    }
}

@main
struct CodexQuotaSleepHelper {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--run"] {
            guard geteuid() == 0 else { exit(EXIT_FAILURE) }
            start(SleepLeaseService())
            RunLoop.current.run()
        } else if arguments == ["--check-release-idle"] {
            guard getuid() != 0, geteuid() == getuid() else { exit(EXIT_FAILURE) }
            checkReleaseIdle()
        } else if arguments.count == 2, arguments[0] == "--install", let uidText = arguments.last {
            guard geteuid() == 0, let uid = UInt32(uidText), uid > 0 else { exit(EXIT_FAILURE) }
            do {
                try Installer.install(for: uid)
            } catch {
                fputs("CodexQuotaSleepHelper install failed: \(error)\n", stderr)
                exit(EXIT_FAILURE)
            }
        } else {
            fputs("Usage: CodexQuotaSleepHelper --install <uid> | --run | --check-release-idle\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private static func start(_ service: SleepLeaseService) {
        service.evaluate()
        let timer = Timer.scheduledTimer(withTimeInterval: Configuration.interval, repeats: true) { _ in
            MainActor.assumeIsolated { service.evaluate() }
        }
        timer.tolerance = Configuration.tolerance
    }

    @MainActor
    private static func checkReleaseIdle() {
        let parent = ProcessInfo.processInfo.environment["TMPDIR"] ?? FileManager.default.temporaryDirectory.path
        guard parent.hasPrefix("/") else { exit(EXIT_FAILURE) }
        let temporary = URL(fileURLWithPath: parent).resolvingSymlinksInPath()
        guard !temporary.path.hasPrefix(Configuration.root) else { exit(EXIT_FAILURE) }
        let path = temporary.appendingPathComponent("CodexQuotaSleepIdle-\(UUID().uuidString)").path
        guard mkdir(path, 0o700) == 0 else { exit(EXIT_FAILURE) }
        // Let the sampler finish early, and bound the lifetime if it goes away.
        signal(SIGTERM, SIG_IGN)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        stop.setEventHandler { CFRunLoopStop(CFRunLoopGetMain()) }
        stop.activate()
        defer { stop.cancel() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 150) { CFRunLoopStop(CFRunLoopGetMain()) }
        start(SleepLeaseService(idleDirectory: path))
        CFRunLoopRun()
        guard rmdir(path) == 0 else { exit(EXIT_FAILURE) }
    }
}

private enum Installer {
    static func install(for uid: UInt32) throws {
        try makeDirectory(Configuration.root, owner: 0, mode: 0o755)
        let userDirectory = userDirectory(for: uid)
        try makeDirectory(userDirectory, owner: uid, mode: 0o700)

        let source = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: source.path) else {
            throw HelperError.invalidSource
        }
        let destination = URL(fileURLWithPath: Configuration.helper)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: source, to: destination)
        try setOwnerAndMode(Configuration.helper, owner: 0, mode: 0o755)

        let plist: [String: Any] = [
            "Label": Configuration.label,
            "ProgramArguments": [Configuration.helper, "--run"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Background"
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist,
            format: .xml,
            options: 0
        )
        try data.write(to: URL(fileURLWithPath: Configuration.daemon), options: .atomic)
        try setOwnerAndMode(Configuration.daemon, owner: 0, mode: 0o644)
        _ = try runFixed("/bin/launchctl", ["bootout", "system/\(Configuration.label)"], allowFailure: true)
        try runFixed("/bin/launchctl", ["bootstrap", "system", Configuration.daemon])
    }
}

/// A directory change is only a hint to run the full reconciliation. The app
/// atomically replaces the lease, so watching its original inode misses renewals.
@MainActor
final class LeaseDirectoryMonitor {
    private var sources: [UInt32: DispatchSourceFileSystemObject] = [:]
    private var pending = false
    private let reconcile: @MainActor () -> Void

    init(reconcile: @escaping @MainActor () -> Void) {
        self.reconcile = reconcile
    }

    @discardableResult
    func watch(directory: String, uid: UInt32) -> Bool {
        if sources[uid] != nil { return true }
        let fd = open(directory, O_EVTONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == uid, info.st_mode & 0o7777 == 0o700 else {
            close(fd)
            return false
        }
        let invalid: DispatchSource.FileSystemEvent = [.delete, .rename, .revoke]
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: invalid.union(.write), queue: .main
        )
        source.setCancelHandler { close(fd) }
        // Cover writes between the initial read and asynchronous registration.
        source.setRegistrationHandler { [weak self] in self?.schedule() }
        source.setEventHandler { [weak self] in
            guard let self, let current = self.sources[uid] else { return }
            if !current.data.isDisjoint(with: invalid) {
                self.sources.removeValue(forKey: uid)?.cancel()
            }
            self.schedule()
        }
        sources[uid] = source
        source.activate()
        return true
    }

    fileprivate func schedule() {
        guard !pending else { return }
        pending = true
        // Coalesce the temporary write, rename and permission change. Never
        // push the deadline back in response to a second write.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
            guard let self else { return }
            self.pending = false
            self.reconcile()
        }
    }

    func stop() {
        for source in sources.values { source.cancel() }
        sources.removeAll()
    }
}

@MainActor
private final class SleepLeaseService {
    private lazy var monitor = LeaseDirectoryMonitor { [weak self] in self?.evaluate() }
    private var isApplying = false
    private var needsRecheck = false
    private var reconciler = TaskSleepLeaseReconciler()

    private let idleDirectory: String?

    init(idleDirectory: String? = nil) {
        self.idleDirectory = idleDirectory
    }

    func evaluate() {
        // Process.waitUntilExit can re-enter the run loop. Retain one wakeup
        // for changes that arrive while a previous command is still running.
        guard !isApplying else {
            needsRecheck = true
            return
        }
        isApplying = true
        defer {
            isApplying = false
            if needsRecheck {
                needsRecheck = false
                monitor.schedule()
            }
        }

        do {
            let journal: Journal?
            if let idleDirectory {
                guard try isSafeDirectory(idleDirectory, owner: getuid(), mode: 0o700) else {
                    throw HelperError.unsafePath
                }
                journal = nil
            } else {
                guard try validRootDirectory() else { throw HelperError.unsafePath }
                journal = try readJournal()
            }
            let leases = try liveLeases()
            try reconciler.reconcile(
                validLeases: leases,
                hasJournal: journal != nil,
                statusMatches: statusMatches
            ) { active in
                // A probe must never execute a power command or publish receipts.
                guard idleDirectory == nil else { throw HelperError.commandFailed }
                guard let lease = leases.max(by: { $0.scannedAt < $1.scannedAt }) else {
                    guard let journal else { throw HelperError.commandFailed }
                    _ = try setSleepDisabled(journal.restoreSleepDisabled)
                    try FileManager.default.removeItem(atPath: Configuration.journal)
                    return
                }
                if journal == nil {
                    try writeJournal(Journal(uid: lease.uid, restoreSleepDisabled: lease.restoreSleepDisabled))
                }
                // The setting and the confirmed state are global across users.
                guard try setSleepDisabled(active) == active else { throw HelperError.commandFailed }
                for currentLease in leases {
                    try writeStatus(for: currentLease, active: active)
                }
            }
            if idleDirectory != nil {
                try FileHandle.standardOutput.write(contentsOf: Data("idle-tick\n".utf8))
            }
        } catch {
            if idleDirectory != nil {
                fputs("CodexQuotaSleepHelper idle check failed: \(error)\n", stderr)
                exit(EXIT_FAILURE)
            }
            reconciler = TaskSleepLeaseReconciler()
            fputs("CodexQuotaSleepHelper recovery error: \(error)\n", stderr)
        }
    }

    private func liveLeases() throws -> [TaskSleepLease] {
        let entries = try FileManager.default.contentsOfDirectory(atPath: idleDirectory ?? Configuration.root)
        // Reject any unexpected input before looking up a UID or reading a real lease.
        guard idleDirectory == nil || entries.isEmpty else { throw HelperError.unsafePath }
        let now = Int64(Date().timeIntervalSince1970)
        var candidates: [TaskSleepLease] = []
        for entry in entries {
            guard
                let uidText = entry.wholeMatch(of: /^uid-(\d+)$/)?.1,
                let uid = UInt32(uidText),
                let lease = try readLease(for: uid),
                lease.uid == uid
            else { continue }
            candidates.append(lease)
        }
        return TaskSleepLeasePolicy.validatedLeases(candidates, now: now) {
            processIsAlive($0.ownerPID, ownedBy: $0.uid)
        }
    }

    private func readLease(for uid: UInt32) throws -> TaskSleepLease? {
        let directory = userDirectory(for: uid)
        guard try isSafeDirectory(directory, owner: uid, mode: 0o700) else { return nil }
        // Watch even when there is no lease yet. The timer also covers failed
        // registrations, dropped events, expiry, and owner death without writes.
        monitor.watch(directory: directory, uid: uid)
        let path = directory + "/lease"
        guard let data = try secureRegularFile(path, owner: uid, maximumSize: 160) else { return nil }
        return TaskSleepLease.decode(data)
    }

    private func readJournal() throws -> Journal? {
        guard let data = try secureRegularFile(Configuration.journal, owner: 0, maximumSize: 32) else {
            return nil
        }
        return Journal(data)
    }

    private func writeJournal(_ journal: Journal) throws {
        let destination = URL(fileURLWithPath: Configuration.journal)
        let pending = destination.appendingPathExtension("pending")
        defer { try? FileManager.default.removeItem(at: pending) }
        try journal.data.write(to: pending, options: .atomic)
        try setOwnerAndMode(pending.path, owner: 0, mode: 0o600)
        // Publish only after the journal meets the recovery reader's checks.
        guard rename(pending.path, destination.path) == 0 else { throw HelperError.unsafePath }
    }

    private func confirmedStatus(for lease: TaskSleepLease, active: Bool) -> Data {
        let flag = active ? 1 : 0
        return Data("1\n\(lease.ownerPID)\n\(lease.scannedAt)\n\(flag)\n\(flag)\n1\n".utf8)
    }

    private func statusMatches(_ lease: TaskSleepLease, active: Bool) throws -> Bool {
        let path = Configuration.root + "/status-\(lease.uid)"
        let data = try secureRegularFile(path, owner: 0, maximumSize: 64, requiredMode: 0o644)
        return data == confirmedStatus(for: lease, active: active)
    }

    private func writeStatus(for lease: TaskSleepLease, active: Bool) throws {
        let path = Configuration.root + "/status-\(lease.uid)"
        try confirmedStatus(for: lease, active: active).write(to: URL(fileURLWithPath: path), options: .atomic)
        try setOwnerAndMode(path, owner: 0, mode: 0o644)
    }

    @discardableResult
    private func setSleepDisabled(_ value: Bool) throws -> Bool {
        let current = try currentSleepDisabled()
        guard current != value else { return current }
        try runFixed("/usr/bin/pmset", ["-a", "disablesleep", value ? "1" : "0"])
        let actual = try currentSleepDisabled()
        guard actual == value else { throw HelperError.commandFailed }
        return actual
    }

    private func currentSleepDisabled() throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "live"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HelperError.commandFailed }
        let text = String(decoding: data, as: UTF8.self)
        if let match = text.wholeMatch(of: /(?s).*SleepDisabled\s+(\d+).*/), let value = Int(match.1) {
            return value != 0
        }
        // `SleepDisabled` is a hidden global override. pmset omits it from
        // `-g live` when no override is stored; absence therefore means the
        // normal/default state, equivalent to `disablesleep 0`.
        return false
    }
}

private enum HelperError: Error {
    case invalidSource
    case unsafePath
    case commandFailed
}

private func userDirectory(for uid: UInt32) -> String {
    Configuration.root + "/uid-\(uid)"
}

private func makeDirectory(_ path: String, owner: UInt32, mode: mode_t) throws {
    var info = stat()
    if lstat(path, &info) == 0 {
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw HelperError.unsafePath }
    } else {
        guard mkdir(path, mode) == 0 else { throw HelperError.unsafePath }
    }
    try setOwnerAndMode(path, owner: owner, mode: mode)
    guard try isSafeDirectory(path, owner: owner, mode: mode) else { throw HelperError.unsafePath }
}

private func setOwnerAndMode(_ path: String, owner: UInt32, mode: mode_t) throws {
    guard chown(path, owner, 0) == 0, chmod(path, mode) == 0 else { throw HelperError.unsafePath }
}

private func validRootDirectory() throws -> Bool {
    try isSafeDirectory(Configuration.root, owner: 0, mode: 0o755)
}

private func isSafeDirectory(_ path: String, owner: UInt32, mode: mode_t) throws -> Bool {
    var info = stat()
    guard lstat(path, &info) == 0 else { return false }
    return (info.st_mode & S_IFMT) == S_IFDIR
        && info.st_uid == owner
        && (info.st_mode & 0o777) == mode
}

private func secureRegularFile(
    _ path: String,
    owner: UInt32,
    maximumSize: Int,
    requiredMode: mode_t? = nil
) throws -> Data? {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard
        fstat(descriptor, &info) == 0,
        (info.st_mode & S_IFMT) == S_IFREG,
        info.st_uid == owner,
        requiredMode.map({ (info.st_mode & 0o7777) == $0 }) ?? ((info.st_mode & 0o077) == 0),
        info.st_size >= 0,
        info.st_size <= maximumSize
    else { return nil }
    let count = Int(info.st_size)
    var bytes = [UInt8](repeating: 0, count: count)
    let readCount = bytes.withUnsafeMutableBytes { buffer in
        read(descriptor, buffer.baseAddress, count)
    }
    guard readCount == count else { return nil }
    return Data(bytes)
}

private func processIsAlive(_ pid: Int32, ownedBy uid: UInt32) -> Bool {
    guard kill(pid, 0) == 0 else { return false }
    var info = proc_bsdinfo()
    return proc_pidinfo(
        pid,
        PROC_PIDTBSDINFO,
        0,
        &info,
        Int32(MemoryLayout<proc_bsdinfo>.size)
    ) == MemoryLayout<proc_bsdinfo>.size && info.pbi_uid == uid
}

@discardableResult
private func runFixed(_ executable: String, _ arguments: [String], allowFailure: Bool = false) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard allowFailure || process.terminationStatus == 0 else { throw HelperError.commandFailed }
    return process.terminationStatus
}

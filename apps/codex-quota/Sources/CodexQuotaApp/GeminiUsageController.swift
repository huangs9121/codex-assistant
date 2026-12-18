import CodexQuotaCore
import Darwin
import Foundation
import Security

/// Reads Antigravity / Gemini 5-hour and weekly quota snapshots primarily via the
/// official Google-signed Antigravity CLI (`agy usage --json`), with optional fallback
/// to the documented `statusLine` push bridge.
///
/// The app never inspects internal `language_server` processes, ports, CSRF tokens,
/// or account credentials.
@MainActor
final class GeminiUsageController {
    enum Source: Equatable, Sendable {
        case live
        case lastLive
        case statusLine
    }

    enum BridgeState: Equatable, Sendable {
        case configured
        case notConfigured
        case customStatusLine(String)
    }

    enum Failure: Error, Equatable, Sendable {
        case cliMissing
        case notLoggedIn
        case noUsageWindows
        case timedOut
        case launchFailed
        case bridgeNotConfigured
        case waitingForTelemetry
        case unreadableSnapshot
    }

    enum Result: Equatable, Sendable {
        case snapshot(QuotaSnapshot, source: Source, stale: Bool, liveFailure: Failure?)
        case unavailable(Failure)
    }

    private static let staleAfter: TimeInterval = 30 * 60
    nonisolated private static let maxSnapshotBytes = 1 * 1_024 * 1_024

    typealias LiveQuery = @Sendable () -> Swift.Result<QuotaSnapshot, Failure>
    private let snapshotURL: URL
    private let query: LiveQuery?
    private var lastLive: QuotaSnapshot?
    private typealias FileSignature = (path: String, modifiedAt: Date, size: Int)
    private var cachedSignature: FileSignature?
    private var cachedStatusLineSnapshot: QuotaSnapshot?

    convenience init() {
        let url = Self.snapshotFileURL
        self.init(snapshotURL: url, query: url == Self.managedSnapshotFileURL ? GeminiCLIUsageClient.fetch : nil)
    }

    init(snapshotURL: URL, query: LiveQuery?) {
        self.snapshotURL = snapshotURL
        self.query = query
    }

    nonisolated static func hasTrustedCLI() -> Bool {
        GeminiCLIUsageClient.locate() != nil
    }

    nonisolated static var storageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CodexQuota/GeminiUsage", isDirectory: true)
    }

    static var snapshotFileURL: URL {
        if let override = ProcessInfo.processInfo.environment["CODEX_QUOTA_GEMINI_QUOTA_PATH"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return URL(fileURLWithPath: override)
        }
        return managedSnapshotFileURL
    }

    private static var managedSnapshotFileURL: URL {
        storageDirectory.appendingPathComponent("statusline-quota.json")
    }

    nonisolated static var bridgeScriptURL: URL {
        storageDirectory.appendingPathComponent("statusline-bridge.sh")
    }

    static var previousCommandFileURL: URL {
        storageDirectory.appendingPathComponent("previous-statusline.json")
    }

    nonisolated static var antigravityCLISettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/settings.json")
    }

    static var manualSlashCommand: String {
        "/statusline \(bridgeCommand)"
    }

    nonisolated private static var bridgeCommand: String {
        "'\(bridgeScriptURL.path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    nonisolated private static func command(in statusLine: Any?) -> String? {
        let value = (statusLine as? [String: Any])?["command"] as? String ?? statusLine as? String
        return value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    nonisolated private static func isManagedCommand(_ command: String) -> Bool {
        command == bridgeCommand || command == bridgeScriptURL.path || command == "\"\(bridgeScriptURL.path)\""
    }

    nonisolated static func bridgeState() -> BridgeState {
        guard
            let data = try? Data(contentsOf: antigravityCLISettingsURL),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let command = command(in: root["statusLine"])
        else {
            return .notConfigured
        }

        guard isManagedCommand(command) else { return .customStatusLine(command) }
        let enabled = ((root["statusLine"] as? [String: Any])?["enabled"] as? Bool) ?? true
        // Earlier builds persisted an unquoted path. Offer configuration again so it can be repaired.
        return enabled && command != bridgeScriptURL.path ? .configured : .notConfigured
    }

    private func recordPush(_ snapshot: QuotaSnapshot, signature: FileSignature, at now: Date) -> QuotaSnapshot {
        if let cached = cachedStatusLineSnapshot, Self.isFresh(cached, at: now) {
            // Bridge timestamps have second precision. Break ties by file time,
            // including rewrites with identical contents, to reject delayed reads.
            guard Self.isFresh(snapshot, at: now),
                  snapshot.observedAt > cached.observedAt ||
                    (snapshot.observedAt == cached.observedAt &&
                     signature.modifiedAt > (cachedSignature?.modifiedAt ?? .distantPast))
            else { return cached }
        }
        cachedSignature = signature
        cachedStatusLineSnapshot = snapshot
        return snapshot
    }

    /// Fast, zero-process check for a fresher `statusLine` push file between live CLI polls.
    func checkStatusLineUpdate(now: Date = Date(), completion: @escaping @MainActor (QuotaSnapshot?) -> Void) {
        let fileURL = snapshotURL
        let previousSignature = cachedSignature
        let previousSnapshot = cachedStatusLineSnapshot

        Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .utility) {
                Self.loadSnapshot(
                    at: fileURL,
                    previousSignature: previousSignature,
                    previousSnapshot: previousSnapshot
                )
            }.value
            guard let self else { return }
            // A full poll or another push may have completed while reading the file.
            // The fast path reports only fresh updates, never a replay of stale data.
            guard case let .loaded(snapshot, signature) = loaded,
                  Self.isFresh(snapshot, at: now),
                  snapshot.observedAt > (lastLive?.observedAt ?? .distantPast)
            else {
                completion(nil)
                return
            }
            let previous = cachedStatusLineSnapshot
            let latest = recordPush(snapshot, signature: signature, at: now)
            completion(latest == previous ? nil : latest)
        }
    }

    func check(now: Date = Date(), completion: @escaping @MainActor (Result) -> Void) {
        let fileURL = snapshotURL
        let query = self.query
        let previousSignature = cachedSignature
        let previousStatusLineSnapshot = cachedStatusLineSnapshot

        Task { @MainActor [weak self] in
            guard let query else {
                let loaded = await Task.detached(priority: .utility) {
                    Self.loadSnapshot(
                        at: fileURL,
                        previousSignature: previousSignature,
                        previousSnapshot: previousStatusLineSnapshot
                    )
                }.value
                guard let self else { return }
                switch loaded {
                case let .loaded(snapshot, signature):
                    let latest = recordPush(snapshot, signature: signature, at: now)
                    completion(.snapshot(latest, source: .statusLine, stale: !Self.isFresh(latest, at: now), liveFailure: nil))
                case .missing:
                    cachedSignature = nil
                    cachedStatusLineSnapshot = nil
                    completion(.unavailable(.waitingForTelemetry))
                case .unconfigured:
                    cachedSignature = nil
                    cachedStatusLineSnapshot = nil
                    completion(.unavailable(.bridgeNotConfigured))
                case .unreadable:
                    cachedSignature = nil
                    cachedStatusLineSnapshot = nil
                    completion(.unavailable(.unreadableSnapshot))
                }
                return
            }

            let outcome = await Task.detached(priority: .utility) { () -> (Swift.Result<QuotaSnapshot, Failure>, LoadOutcome) in
                let live = query()
                let pushed = Self.loadSnapshot(
                    at: fileURL,
                    previousSignature: previousSignature,
                    previousSnapshot: previousStatusLineSnapshot
                )
                return (live, pushed)
            }.value

            guard let self else { return }
            let checkNow = Date()
            var pushedSnapshot: QuotaSnapshot?
            if case let .loaded(snapshot, signature) = outcome.1 {
                pushedSnapshot = recordPush(snapshot, signature: signature, at: checkNow)
            } else {
                cachedSignature = nil
                cachedStatusLineSnapshot = nil
            }

            let validPush = pushedSnapshot.flatMap {
                $0.observedAt <= checkNow && Self.cacheIsCurrent($0, at: checkNow) ? $0 : nil
            }
            switch outcome.0 {
            case let .success(liveSnapshot):
                lastLive = liveSnapshot
                if let pushedSnapshot = validPush, pushedSnapshot.observedAt > liveSnapshot.observedAt {
                    completion(.snapshot(
                        pushedSnapshot,
                        source: .statusLine,
                        stale: !Self.isFresh(pushedSnapshot, at: checkNow),
                        liveFailure: nil
                    ))
                } else {
                    completion(.snapshot(liveSnapshot, source: .live, stale: false, liveFailure: nil))
                }
            case let .failure(failure):
                if failure == .notLoggedIn { lastLive = nil }
                if let previous = lastLive, Self.cacheIsCurrent(previous, at: checkNow),
                   previous.observedAt >= (validPush?.observedAt ?? .distantPast) {
                    completion(.snapshot(
                        previous,
                        source: .lastLive,
                        stale: Self.isStale(previous.observedAt, at: checkNow),
                        liveFailure: failure
                    ))
                    return
                }
                if let pushedSnapshot {
                    completion(.snapshot(
                        pushedSnapshot,
                        source: .statusLine,
                        stale: !Self.isFresh(pushedSnapshot, at: checkNow),
                        liveFailure: failure
                    ))
                    return
                }
                if failure == .cliMissing {
                    switch Self.bridgeState() {
                    case .configured:
                        completion(.unavailable(.waitingForTelemetry))
                    case .notConfigured, .customStatusLine:
                        completion(.unavailable(.cliMissing))
                    }
                } else {
                    completion(.unavailable(failure))
                }
            }
        }
    }

    /// Writes the lightweight bridge script and registers it in `~/.gemini/antigravity-cli/settings.json`.
    /// Preserves any existing user `statusLine` command by forwarding stdin/stdout through the bridge.
    @discardableResult
    static func installStatusLineBridge() throws -> BridgeState {
        let fileManager = FileManager.default
        try prepareStorageDirectory()

        let settingsURL = antigravityCLISettingsURL
        try fileManager.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var root: [String: Any] = [:]
        if fileManager.fileExists(atPath: settingsURL.path) {
            let data = try Data(contentsOf: settingsURL)
            if !data.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw NSError(
                        domain: "CodexQuota.GeminiBridge",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "现有 ~/.gemini/antigravity-cli/settings.json 不是有效的 JSON 对象，未修改原文件。"]
                    )
                }
                root = parsed
            }
        }

        let current = root["statusLine"]
        let alreadyManaged = command(in: current).map(isManagedCommand) ?? false
        let previous = alreadyManaged ? try savedStatusLine() : current
        if !alreadyManaged {
            if let previous {
                let saved = try JSONSerialization.data(withJSONObject: ["statusLine": previous], options: [.prettyPrinted, .sortedKeys])
                try saved.write(to: previousCommandFileURL, options: .atomic)
            } else if fileManager.fileExists(atPath: previousCommandFileURL.path) {
                try fileManager.removeItem(at: previousCommandFileURL)
            }
        }
        let previousOptions = previous as? [String: Any] ?? [:]
        let previousEnabled = (previousOptions["enabled"] as? Bool) ?? true
        let previousIsCommand = (previousOptions["type"] as? String ?? "command") == "command"
        let chain = previousEnabled && previousIsCommand ? command(in: previous) : nil
        if let chain {
            try writeChainedCommandFile(chain)
        } else if fileManager.fileExists(atPath: chainedCommandFileURL.path) {
            try fileManager.removeItem(at: chainedCommandFileURL)
        }
        try writeBridgeScript()

        var statusLineEntry = chain == nil ? ["stack_with_default": true] : previousOptions
        statusLineEntry["type"] = "command"
        statusLineEntry["command"] = bridgeCommand
        statusLineEntry["enabled"] = true
        root["statusLine"] = statusLineEntry

        let updated = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try updated.write(to: settingsURL, options: .atomic)
        return bridgeState()
    }

    /// Removes the bridge from `~/.gemini/antigravity-cli/settings.json` and restores any previous
    /// user `statusLine` entry that was backed up before installation.
    @discardableResult
    static func removeStatusLineBridge() throws -> BridgeState {
        let fileManager = FileManager.default
        let settingsURL = antigravityCLISettingsURL
        guard fileManager.fileExists(atPath: settingsURL.path) else {
            return .notConfigured
        }

        let data = try Data(contentsOf: settingsURL)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = command(in: root["statusLine"]),
              isManagedCommand(command)
        else {
            return bridgeState()
        }

        if let previousStatusLine = try savedStatusLine() {
            root["statusLine"] = previousStatusLine
        } else {
            root.removeValue(forKey: "statusLine")
        }

        let updated = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try updated.write(to: settingsURL, options: .atomic)
        try? fileManager.removeItem(at: previousCommandFileURL)
        try? fileManager.removeItem(at: chainedCommandFileURL)
        try? fileManager.removeItem(at: managedSnapshotFileURL)
        return bridgeState()
    }

    private static func savedStatusLine() throws -> Any? {
        guard FileManager.default.fileExists(atPath: previousCommandFileURL.path) else { return nil }
        let data = try Data(contentsOf: previousCommandFileURL)
        guard let saved = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let statusLine = saved["statusLine"]
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return statusLine
    }

    private static var chainedCommandFileURL: URL {
        storageDirectory.appendingPathComponent("previous-statusline.cmd")
    }

    private static func writeChainedCommandFile(_ command: String) throws {
        try command.write(to: chainedCommandFileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: chainedCommandFileURL.path)
    }

    // The CLI's /statusline command replaces the entry without our backup and
    // forwarding step. Only the in-app installer can safely migrate a custom entry.
    static func validateManualBridgeSettings(at url: URL) throws {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        }
        guard !data.isEmpty else { return }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let current = root["statusLine"], !(current is NSNull) else { return }
        guard command(in: current).map(isManagedCommand) == true else {
            throw NSError(
                domain: "CodexQuota.GeminiBridge",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "已有自定义 statusLine。为保留原设置，请使用「一键配置」。"]
            )
        }
    }

    static func ensureBridgeScriptExists() throws {
        try validateManualBridgeSettings(at: antigravityCLISettingsURL)
        try prepareStorageDirectory()
        try writeBridgeScript()
    }

    private static func prepareStorageDirectory() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: storageDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storageDirectory.path)
    }

    private static func writeBridgeScript() throws {
        let script = """
        #!/bin/bash
        set -u
        STATE_DIR="${0%/*}"
        OUT="$STATE_DIR/statusline-quota.json"
        CHAIN_FILE="$STATE_DIR/previous-statusline.cmd"
        PAYLOAD="$(/bin/cat)"
        write_snapshot() {
            local quota plan plan_field now tmp
            quota="$(printf '%s' "$PAYLOAD" | /usr/bin/plutil -extract quota json -expect dictionary -o - -- - 2>/dev/null)" || return
            plan="$(printf '%s' "$PAYLOAD" | /usr/bin/plutil -extract plan_tier raw -expect string -o - -- - 2>/dev/null)" || plan=""
            plan_field=""
            local plan_pattern='^[a-zA-Z0-9_. -]{1,64}$'
            if [[ "$plan" =~ $plan_pattern ]]; then
                plan_field=",\\"plan_tier\\":\\"$plan\\""
            fi
            now="$(/bin/date +%s)" || return
            tmp="$(/usr/bin/mktemp "$STATE_DIR/.statusline-quota.XXXXXX" 2>/dev/null)" || return
            if printf '{"version":1,"receivedAt":%s,"payload":{"quota":%s%s}}\\n' "$now" "$quota" "$plan_field" > "$tmp"; then
                /bin/mv -f "$tmp" "$OUT" 2>/dev/null || /bin/rm -f "$tmp"
            else
                /bin/rm -f "$tmp"
            fi
        }
        write_snapshot
        if [ -s "$CHAIN_FILE" ]; then
            PREV_CMD="$(/bin/cat "$CHAIN_FILE")"
            if [ -n "$PREV_CMD" ]; then
                printf '%s' "$PAYLOAD" | /bin/sh -c "$PREV_CMD"
                exit $?
            fi
        fi
        exit 0
        """
        try script.write(to: bridgeScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bridgeScriptURL.path)
    }

    private enum LoadOutcome: Sendable {
        case loaded(QuotaSnapshot, FileSignature)
        case missing
        case unconfigured
        case unreadable
    }

    nonisolated private static func loadSnapshot(
        at url: URL,
        previousSignature: FileSignature?,
        previousSnapshot: QuotaSnapshot?
    ) -> LoadOutcome {
        // The bridge replaces the file atomically. Re-read its size and timestamp.
        var url = url
        url.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard
            let values = try? url.resourceValues(forKeys: keys),
            values.isRegularFile == true,
            let size = values.fileSize,
            let modifiedAt = values.contentModificationDate
        else {
            return .missing
        }
        guard size > 0, size <= maxSnapshotBytes else {
            return .unreadable
        }

        let signature = (path: url.path, modifiedAt: modifiedAt, size: size)
        if let previousSignature, let previousSnapshot,
           previousSignature.path == signature.path,
           previousSignature.modifiedAt == signature.modifiedAt,
           previousSignature.size == signature.size
        {
            return .loaded(previousSnapshot, signature)
        }

        guard
            let data = try? Data(contentsOf: url),
            let snapshot = GeminiUsageParser.statusLineSnapshot(from: data, fallbackObservedAt: modifiedAt)
        else {
            return .unreadable
        }
        return .loaded(snapshot, signature)
    }

    private static func isStale(_ observedAt: Date, at now: Date) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return age < 0 || age > staleAfter
    }

    private static func isFresh(_ snapshot: QuotaSnapshot, at now: Date) -> Bool {
        !isStale(snapshot.observedAt, at: now) && cacheIsCurrent(snapshot, at: now)
    }

    private static func cacheIsCurrent(_ snapshot: QuotaSnapshot, at now: Date) -> Bool {
        let resetDates = [snapshot.resetsAt, snapshot.secondaryWindow?.resetsAt].compactMap { $0 }
        if resetDates.contains(where: { $0 <= now }) { return false }
        if resetDates.isEmpty { return !isStale(snapshot.observedAt, at: now) }
        return true
    }
}

/// Runs `agy usage --json` from a Google LLC-signed Antigravity CLI install.
private enum GeminiCLIUsageClient {
    /// Google LLC Developer ID. Unsigned shims or other signers are never executed.
    private static let requirement = """
        anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] \
        and certificate leaf[subject.OU] = "EQHXZ8M8AV"
        """

    static func fetch() -> Swift.Result<QuotaSnapshot, GeminiUsageController.Failure> {
        guard let cli = locate() else { return .failure(.cliMissing) }
        switch run(cli, ["usage", "--json"], timeout: 25) {
        case let .failure(failure):
            return .failure(failure)
        case let .success(output):
            if let snapshot = GeminiUsageParser.cliUsageSnapshot(from: output, observedAt: Date()) {
                return .success(snapshot)
            }
            let text = String(decoding: output, as: UTF8.self).lowercased()
            if text.contains("not logged in") || text.contains("agy login") || text.contains("unauthenticated") || text.contains("sign in") {
                return .failure(.notLoggedIn)
            }
            return .failure(.noUsageWindows)
        }
    }

    static func locate() -> URL? {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".gemini/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
            home.appendingPathComponent(".local/bin/agy")
        ]
        return candidates.lazy
            .map { $0.resolvingSymlinksInPath() }
            .first { fileManager.isExecutableFile(atPath: $0.path) && isTrusted($0) }
    }

    private static func isTrusted(_ url: URL) -> Bool {
        var code: SecStaticCode?
        var trusted: SecRequirement?
        guard
            SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
            let code,
            SecRequirementCreateWithString(requirement as CFString, [], &trusted) == errSecSuccess,
            let trusted
        else { return false }
        return SecStaticCodeCheckValidity(code, [], trusted) == errSecSuccess
    }

    private static func run(
        _ executable: URL,
        _ arguments: [String],
        timeout: TimeInterval
    ) -> Swift.Result<Data, GeminiUsageController.Failure> {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment()
        process.currentDirectoryURL = workingDirectory()
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        let deadline = DispatchTime.now() + timeout
        do { try process.run() } catch { return .failure(.launchFailed) }

        defer {
            if process.isRunning {
                process.terminate()
                if exited.wait(timeout: .now() + 2) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        let limit = 256 * 1_024
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1_024)
        var descriptor = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while true {
            let now = DispatchTime.now()
            guard now < deadline else { return .failure(.timedOut) }
            let remaining = deadline.uptimeNanoseconds - now.uptimeNanoseconds
            let milliseconds = Int32(clamping: (remaining + 999_999) / 1_000_000)
            let ready = poll(&descriptor, 1, milliseconds)
            if ready == 0 { return .failure(.timedOut) }
            if ready < 0 {
                if errno == EINTR { continue }
                return .failure(.launchFailed)
            }
            let count = buffer.withUnsafeMutableBytes { bytes in
                read(descriptor.fd, bytes.baseAddress, bytes.count)
            }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(.launchFailed)
            }
            output.append(contentsOf: buffer.prefix(min(count, limit - output.count)))
        }
        guard exited.wait(timeout: deadline) == .success else { return .failure(.timedOut) }
        return .success(output)
    }

    private static func environment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8"
        ]
        for key in [
            "HOME", "USER", "LOGNAME", "TMPDIR",
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
            "http_proxy", "https_proxy", "all_proxy", "no_proxy"
        ] {
            environment[key] = inherited[key]
        }
        environment["HOME"] = environment["HOME"] ?? NSHomeDirectory()
        return environment
    }

    private static func workingDirectory() -> URL {
        let url = GeminiUsageController.storageDirectory
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

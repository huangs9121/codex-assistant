import CodexQuotaCore
import Foundation

/// Lists local Antigravity (Gemini) conversations from `~/.gemini/antigravity/brain`
/// and interactive `agy` CLI sessions running in a terminal.
/// Only reads small head/tail chunks of `transcript.jsonl`; never copies conversation bodies.
enum AntigravitySessionScanner {
    private static let folderLimit = 30
    private static let headReadBytes = 16 * 1_024
    private static let tailReadBytes = 32 * 1_024

    static func scan(now: Date = Date()) -> [AntigravitySession] {
        desktopSessions(now: now) + terminalSessions(now: now)
    }

    private static func desktopSessions(now: Date) -> [AntigravitySession] {
        let fileManager = FileManager.default
        let brainRoot = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)

        guard let folders = try? fileManager.contentsOfDirectory(
            at: brainRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let transcripts: [(id: String, url: URL, modifiedAt: Date, size: Int)] = folders.compactMap { folder in
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                return nil
            }
            let transcript = folder
                .appendingPathComponent(".system_generated/logs/transcript.jsonl")
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
            guard
                let values = try? transcript.resourceValues(forKeys: keys),
                values.isRegularFile == true,
                let modifiedAt = values.contentModificationDate,
                let size = values.fileSize,
                size > 0
            else {
                return nil
            }
            return (folder.lastPathComponent, transcript, modifiedAt, size)
        }

        return transcripts
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .prefix(folderLimit)
            .compactMap { entry in
                guard let chunks = readHeadAndTail(of: entry.url, fileSize: entry.size) else {
                    return nil
                }
                return AntigravitySessionParser.desktopSession(
                    conversationID: entry.id,
                    headData: chunks.head,
                    tailData: chunks.tail,
                    fileModifiedAt: entry.modifiedAt,
                    now: now
                )
            }
    }

    private static func terminalSessions(now: Date) -> [AntigravitySession] {
        guard let list = TaskStatusController.processOutput("/bin/ps", ["-axo", "pid=,tty=,args="]) else {
            return []
        }
        return AntigravitySessionParser.terminalProcesses(processList: list).map { process in
            AntigravitySessionParser.terminalSession(
                process: process,
                cwd: workingDirectory(of: process.pid),
                now: now
            )
        }
    }

    private static func workingDirectory(of pid: Int) -> String? {
        TaskStatusController.processOutput("/usr/sbin/lsof", ["-a", "-p", String(pid), "-d", "cwd", "-Fn"])?
            .split(separator: "\n")
            .first { $0.hasPrefix("n") }
            .map { String($0.dropFirst()) }
    }

    private static func readHeadAndTail(of url: URL, fileSize: Int) -> (head: Data, tail: Data)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        if fileSize <= headReadBytes + tailReadBytes {
            guard let full = try? handle.read(upToCount: headReadBytes + tailReadBytes) else { return nil }
            return (full, full)
        }

        guard let head = try? handle.read(upToCount: headReadBytes) else { return nil }
        let tailOffset = UInt64(max(0, fileSize - tailReadBytes))
        do {
            try handle.seek(toOffset: tailOffset)
        } catch {
            return (head, head)
        }
        let tail = (try? handle.read(upToCount: tailReadBytes)) ?? Data()
        return (head, tail)
    }
}

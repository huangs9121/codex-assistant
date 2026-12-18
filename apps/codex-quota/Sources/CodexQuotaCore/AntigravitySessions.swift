import Foundation

/// A local Antigravity (Gemini) conversation or running terminal `agy` session.
/// Built strictly from read-only inspection of local transcript metadata/tail and
/// interactive `agy` terminal processes.
public struct AntigravitySession: Equatable, Sendable, Identifiable {
    public enum Status: Equatable, Sendable {
        case running
        case waiting
        case completed
    }

    public enum Origin: Equatable, Sendable {
        case desktop(conversationID: String)
        case terminal(CodexCLIProcess)
    }

    public let id: String
    public let title: String
    public let folderName: String?
    public let lastActiveAt: Date
    public let status: Status
    public let origin: Origin

    public init(
        id: String,
        title: String,
        folderName: String?,
        lastActiveAt: Date,
        status: Status,
        origin: Origin
    ) {
        self.id = id
        self.title = title
        self.folderName = folderName
        self.lastActiveAt = lastActiveAt
        self.status = status
        self.origin = origin
    }
}

public enum AntigravitySessionParser {
    /// Recent transcript writes indicate an active turn unless the last step already completed a reply.
    public static let runningWindow: TimeInterval = 60
    /// Keep `ask_question` waiting indicators relevant for recently active conversations.
    public static let waitingWindow: TimeInterval = 6 * 3_600

    /// Parses one Antigravity conversation from the head and tail chunks of its
    /// `transcript.jsonl` file plus the file modification time.
    public static func desktopSession(
        conversationID: String,
        headData: Data,
        tailData: Data,
        fileModifiedAt: Date,
        now: Date = Date()
    ) -> AntigravitySession? {
        let trimmedID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidConversationID(trimmedID) else { return nil }

        let headObjects = parseJSONLines(headData)
        let tailObjects = parseJSONLines(tailData)
        guard !headObjects.isEmpty || !tailObjects.isEmpty else { return nil }

        let title = extractTitle(from: headObjects)
            ?? extractTitle(from: tailObjects)
            ?? "Antigravity · \(String(trimmedID.prefix(8)))"

        let latest = tailObjects.last ?? headObjects.last
        let latestDate = latest.flatMap { parseDate($0["created_at"]) }
        let lastActiveAt = max(fileModifiedAt, latestDate ?? fileModifiedAt)
        let status = inferStatus(latest: latest, lastActiveAt: lastActiveAt, now: now)

        return AntigravitySession(
            id: trimmedID,
            title: title,
            folderName: nil,
            lastActiveAt: lastActiveAt,
            status: status,
            origin: .desktop(conversationID: trimmedID)
        )
    }

    /// Interactive `agy` CLIs attached to a terminal, from `ps -axo pid=,tty=,args=`.
    /// Non-interactive `-p`/`--print`/`--prompt` runs and background processes (`??`) are skipped.
    public static func terminalProcesses(processList: String) -> [CodexCLIProcess] {
        processList.split(separator: "\n").compactMap { line in
            let parts = line.split(maxSplits: 2, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 3, let pid = Int(parts[0]), parts[1] != "??" else { return nil }
            let args = parts[2].split(whereSeparator: { $0.isWhitespace })
            guard let executable = args.first, executable.split(separator: "/").last == "agy" else { return nil }
            // ps flattens argument boundaries. A path with spaces can look
            // like multiple positional words. Keep looking for explicit batch
            // flags, but only treat the first positional word as a subcommand.
            var commandPosition = true
            var options = args.dropFirst().makeIterator()
            scan: while let arg = options.next() {
                let flag = arg.prefix(while: { $0 != "=" })
                switch flag {
                case "-p", "--print", "--prompt", "-h", "--help", "-v", "--version":
                    return nil
                case "--project", "--model", "-m", "--mode", "--cwd", "--profile":
                    if !arg.contains("=") { _ = options.next() }
                case "-i", "--prompt-interactive", "--":
                    break scan
                case "usage", "version", "help", "login", "logout", "auth", "update":
                    if commandPosition { return nil }
                default:
                    if !arg.hasPrefix("-") { commandPosition = false }
                }
            }
            return CodexCLIProcess(pid: pid, tty: String(parts[1]))
        }
    }

    public static func terminalSession(process: CodexCLIProcess, cwd: String?, now: Date) -> AntigravitySession {
        let folder = cwd.map { URL(fileURLWithPath: $0).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
        return AntigravitySession(
            id: "terminal:\(process.pid)",
            title: "agy" + (folder.map { " · \($0)" } ?? ""),
            folderName: folder,
            lastActiveAt: now,
            status: .running,
            origin: .terminal(process)
        )
    }

    /// Active desktop conversations first, then interactive terminal CLIs, then completed conversations.
    /// Hidden completed IDs stay out of the list until new activity reactivates the conversation.
    public static func visible(
        _ sessions: [AntigravitySession],
        hiddenIDs: Set<String>,
        limit: Int
    ) -> [AntigravitySession] {
        func rank(_ session: AntigravitySession) -> Int {
            if session.status == .completed { return 2 }
            if case .terminal = session.origin { return 1 }
            return 0
        }
        return Array(sessions
            .filter { $0.status != .completed || !hiddenIDs.contains($0.id) }
            .sorted { rank($0) == rank($1) ? $0.lastActiveAt > $1.lastActiveAt : rank($0) < rank($1) }
            .prefix(limit))
    }

    private static func isValidConversationID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9_-]{8,128}$"#, options: .regularExpression) != nil
    }

    private static func parseJSONLines(_ data: Data) -> [[String: Any]] {
        guard !data.isEmpty else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("{"), line.hasSuffix("}"),
                  let lineData = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
            else { return nil }
            return object
        }
    }

    private static func extractTitle(from objects: [[String: Any]]) -> String? {
        for object in objects {
            let type = (object["type"] as? String)?.uppercased()
            let source = (object["source"] as? String)?.uppercased()
            guard type == "USER_INPUT" || source == "USER_EXPLICIT",
                  let content = object["content"] as? String
            else { continue }
            if let cleaned = cleanPromptTitle(content) {
                return cleaned
            }
        }
        return nil
    }

    private static func cleanPromptTitle(_ raw: String) -> String? {
        var text = raw
        if let start = text.range(of: "<USER_REQUEST>"),
           let end = text.range(of: "</USER_REQUEST>", range: start.upperBound..<text.endIndex)
        {
            text = String(text[start.upperBound..<end.lowerBound])
        } else {
            let stripTags = ["ADDITIONAL_METADATA", "USER_SETTINGS_CHANGE", "SYSTEM_MESSAGE"]
            for tag in stripTags {
                let pattern = "<\(tag)>[\\s\\S]*?</\(tag)>"
                text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            }
            text = text.replacingOccurrences(of: "<USER_REQUEST>", with: "")
            text = text.replacingOccurrences(of: "</USER_REQUEST>", with: "")
        }

        let collapsed = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        if collapsed.count <= 80 {
            return collapsed
        }
        return String(collapsed.prefix(79)) + "…"
    }

    private static func inferStatus(
        latest: [String: Any]?,
        lastActiveAt: Date,
        now: Date
    ) -> AntigravitySession.Status {
        guard let latest else { return .completed }
        let age = now.timeIntervalSince(lastActiveAt)
        let type = (latest["type"] as? String)?.uppercased() ?? ""
        let stepStatus = (latest["status"] as? String)?.uppercased() ?? ""
        let toolCalls = latest["tool_calls"] as? [[String: Any]] ?? []

        if stepStatus == "WAITING" || stepStatus == "WAITING_FOR_USER" {
            return age <= waitingWindow ? .waiting : .completed
        }

        if type == "PLANNER_RESPONSE",
           toolCalls.contains(where: { ($0["name"] as? String) == "ask_question" }),
           age <= waitingWindow
        {
            return .waiting
        }

        if stepStatus == "RUNNING" || stepStatus == "IN_PROGRESS" || stepStatus == "PENDING" {
            return age <= waitingWindow ? .running : .completed
        }

        if type == "PLANNER_RESPONSE", toolCalls.isEmpty, stepStatus == "DONE" {
            return .completed
        }

        if age >= -5 && age <= runningWindow {
            return .running
        }
        return .completed
    }

    private static func parseDate(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }
}

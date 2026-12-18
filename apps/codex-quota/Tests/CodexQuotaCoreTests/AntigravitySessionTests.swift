import CodexQuotaCore
import Foundation

enum AntigravitySessionTests {
    static var all: [(String, () -> Bool)] { [
        ("Antigravity session extracts clean title and completed state from transcript", desktopCompleted),
        ("Antigravity session marks ask_question step as waiting and clears after reply", desktopWaitingAndCleared),
        ("Antigravity session marks active tool loop or RUNNING step as running", desktopRunning),
        ("Antigravity session rejects invalid ids and empty transcripts", desktopRejects),
        ("Antigravity terminal processes keep only interactive agy CLIs", terminalProcesses),
        ("Antigravity visible sessions sort active first and respect hidden completed ids", visibleOrder)
    ] }

    private static let now = ISO8601DateFormatter().date(from: "2026-11-23T15:10:00Z")!

    private static func jsonl(_ lines: [[String: Any]]) -> Data {
        let raw = lines.compactMap { obj -> String? in
            guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }.joined(separator: "\n")
        return Data(raw.utf8)
    }

    private static func desktopCompleted() -> Bool {
        let data = jsonl([
            [
                "step_index": 0,
                "source": "USER_EXPLICIT",
                "type": "USER_INPUT",
                "status": "DONE",
                "created_at": "2026-11-23T14:52:00Z",
                "content": "<USER_REQUEST>\n增加一下Gemini的额度监控功能\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nLocal time\n</ADDITIONAL_METADATA>"
            ],
            [
                "step_index": 1,
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "status": "DONE",
                "created_at": "2026-11-23T15:09:40Z",
                "content": "已完成"
            ]
        ])
        let parsed = AntigravitySessionParser.desktopSession(
            conversationID: "ed34ce24-ad1d-4dc5-82e9-27ef5c92cffa",
            headData: data,
            tailData: data,
            fileModifiedAt: now.addingTimeInterval(-20),
            now: now
        )
        return parsed?.title == "增加一下Gemini的额度监控功能"
            && parsed?.status == .completed
            && parsed?.origin == .desktop(conversationID: "ed34ce24-ad1d-4dc5-82e9-27ef5c92cffa")
    }

    private static func desktopWaitingAndCleared() -> Bool {
        let waitingData = jsonl([
            [
                "step_index": 0,
                "type": "USER_INPUT",
                "status": "DONE",
                "created_at": "2026-11-23T14:52:00Z",
                "content": "<USER_REQUEST>\n确认一下方案\n</USER_REQUEST>"
            ],
            [
                "step_index": 1,
                "type": "PLANNER_RESPONSE",
                "status": "DONE",
                "created_at": "2026-11-23T15:05:00Z",
                "tool_calls": [["name": "ask_question", "args": [:]]]
            ]
        ])
        let waiting = AntigravitySessionParser.desktopSession(
            conversationID: "11111111-2222-3333-4444-555555555555",
            headData: waitingData,
            tailData: waitingData,
            fileModifiedAt: now.addingTimeInterval(-300),
            now: now
        )
        let afterReplyData = jsonl([
            [
                "step_index": 0,
                "type": "USER_INPUT",
                "status": "DONE",
                "created_at": "2026-11-23T14:52:00Z",
                "content": "<USER_REQUEST>\n确认一下方案\n</USER_REQUEST>"
            ],
            [
                "step_index": 2,
                "type": "PLANNER_RESPONSE",
                "status": "DONE",
                "created_at": "2026-11-23T15:08:00Z",
                "content": "好的，已完成"
            ]
        ])
        let afterReply = AntigravitySessionParser.desktopSession(
            conversationID: "11111111-2222-3333-4444-555555555555",
            headData: afterReplyData,
            tailData: afterReplyData,
            fileModifiedAt: now.addingTimeInterval(-120),
            now: now
        )
        return waiting?.status == .waiting && afterReply?.status == .completed
    }

    private static func desktopRunning() -> Bool {
        let runningToolLoop = jsonl([
            [
                "step_index": 0,
                "type": "USER_INPUT",
                "status": "DONE",
                "created_at": "2026-11-23T15:09:00Z",
                "content": "Run tests"
            ],
            [
                "step_index": 1,
                "type": "GENERIC",
                "status": "DONE",
                "created_at": "2026-11-23T15:09:45Z",
                "content": "tool output"
            ]
        ])
        let active = AntigravitySessionParser.desktopSession(
            conversationID: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            headData: runningToolLoop,
            tailData: runningToolLoop,
            fileModifiedAt: now.addingTimeInterval(-15),
            now: now
        )
        let stale = AntigravitySessionParser.desktopSession(
            conversationID: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            headData: runningToolLoop,
            tailData: runningToolLoop,
            fileModifiedAt: now.addingTimeInterval(-120),
            now: now.addingTimeInterval(180)
        )
        return active?.status == .running && stale?.status == .completed
    }

    private static func desktopRejects() -> Bool {
        let valid = jsonl([["type": "USER_INPUT", "status": "DONE", "content": "hi"]])
        return AntigravitySessionParser.desktopSession(
            conversationID: "../escape", headData: valid, tailData: valid, fileModifiedAt: now, now: now
        ) == nil
            && AntigravitySessionParser.desktopSession(
                conversationID: "short", headData: valid, tailData: valid, fileModifiedAt: now, now: now
            ) == nil
            && AntigravitySessionParser.desktopSession(
                conversationID: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                headData: Data(), tailData: Data(), fileModifiedAt: now, now: now
            ) == nil
    }

    private static func terminalProcesses() -> Bool {
        let ps = """
          701 ttys001  agy
          702 ttys002  /usr/local/bin/agy --mode=auto
          703 ttys003  agy -p "summarize"
          704 ttys004  agy --print "hello"
          705 ??       /Applications/Antigravity.app/Contents/MacOS/Antigravity
          706 ttys005  agy-helper
          707 ttys006  vim agy
          708 ttys007  /usr/local/bin/agy usage --json
          709 ttys008  agy --help
          710 ttys009  agy --version
          711 ttys010  agy --print=summary
          712 ttys011  /usr/bin/env agy usage
          713 ttys012  agy login
          714 ttys013  /usr/local/bin/agy --project auth
          715 ttys014  agy -i please update the code
          716 ttys015  agy --mode=auto usage --json
          717 ttys016  agy --cwd /tmp/My Project -p summarize
          718 ttys017  agy --project My Project --print=hello
          719 ttys018  agy --cwd /tmp/My Work --prompt summarize
          720 ttys019  agy -i explain how to use -p
        """
        let found = AntigravitySessionParser.terminalProcesses(processList: ps)
        let session = AntigravitySessionParser.terminalSession(
            process: found[0],
            cwd: "/Volumes/Example/Projects/测试工程",
            now: now
        )
        return found == [CodexCLIProcess(pid: 701, tty: "ttys001"), CodexCLIProcess(pid: 702, tty: "ttys002"),
                         CodexCLIProcess(pid: 714, tty: "ttys013"), CodexCLIProcess(pid: 715, tty: "ttys014"),
                         CodexCLIProcess(pid: 720, tty: "ttys019")]
            && session.title == "agy · 测试工程"
            && session.status == .running
            && session.origin == .terminal(CodexCLIProcess(pid: 701, tty: "ttys001"))
    }

    private static func visibleOrder() -> Bool {
        func make(_ id: String, _ status: AntigravitySession.Status, _ minutesAgo: Double) -> AntigravitySession {
            AntigravitySession(
                id: id,
                title: id,
                folderName: nil,
                lastActiveAt: now.addingTimeInterval(-minutesAgo * 60),
                status: status,
                origin: .desktop(conversationID: id)
            )
        }
        let sessions = [
            make("done-new", .completed, 1),
            make("running-old", .running, 30),
            make("waiting", .waiting, 5),
            make("hidden-done", .completed, 2),
            make("hidden-running", .running, 3)
        ]
        let terminal = AntigravitySessionParser.terminalSession(
            process: CodexCLIProcess(pid: 9, tty: "ttys009"),
            cwd: nil,
            now: now
        )
        let visible = AntigravitySessionParser.visible(
            sessions + [terminal],
            hiddenIDs: ["hidden-done", "hidden-running"],
            limit: 10
        ).map(\.id)
        return visible == ["hidden-running", "waiting", "running-old", "terminal:9", "done-new"]
    }
}

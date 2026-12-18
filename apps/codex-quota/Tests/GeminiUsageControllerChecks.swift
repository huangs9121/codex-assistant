import CodexQuotaCore
import Foundation

/// All reads and writes use a temporary fixture. No agy installation or credentials are needed.
@main
@MainActor
private enum GeminiUsageControllerChecks {
    typealias Controller = GeminiUsageController

    private static func check(_ name: String, _ passed: Bool) {
        guard passed else { fatalError("FAIL \(name)") }
        print("PASS \(name)")
    }

    private static func poll(_ controller: Controller) async -> Controller.Result {
        await withCheckedContinuation { continuation in
            controller.check { continuation.resume(returning: $0) }
        }
    }

    private static func fastPoll(_ controller: Controller) async -> Int? {
        let pushed: QuotaSnapshot? = await withCheckedContinuation { continuation in
            controller.checkStatusLineUpdate { continuation.resume(returning: $0) }
        }
        return pushed?.remainingPercent
    }

    static func main() async throws {
        let filesystem = FileManager.default
        let folder = filesystem.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try filesystem.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? filesystem.removeItem(at: folder) }
        let file = folder.appendingPathComponent("snapshot.json")
        let now = Int(Date().timeIntervalSince1970)
        func push(age: Int, remaining: Int = 15, resetIn: Int = 10_000) throws {
            let payload: [String: Any] = [
                "receivedAt": now - age,
                "quota": ["gemini-5h": ["remaining_fraction": Double(remaining) / 100, "reset_in_seconds": resetIn]]
            ]
            try JSONSerialization.data(withJSONObject: payload).write(to: file, options: .atomic)
        }

        // Removing this file simulates a CLI timeout without launching a process.
        let marker = folder.appendingPathComponent("cli-ready")
        let live = QuotaSnapshot(remainingPercent: 80, observedAt: Date(timeIntervalSince1970: Double(now - 180)),
                                 resetsAt: Date().addingTimeInterval(5000), windowDuration: 18000)
        let controller = Controller(snapshotURL: file) {
            FileManager.default.fileExists(atPath: marker.path) ? .success(live) : .failure(.timedOut)
        }
        try Data().write(to: marker)
        try push(age: 300)
        check("Live CLI beats an older push", await poll(controller) == .snapshot(live, source: .live, stale: false, liveFailure: nil))
        try filesystem.removeItem(at: marker)
        check("Timeout retains newer live cache", await poll(controller) == .snapshot(live, source: .lastLive, stale: false, liveFailure: .timedOut))
        check("Old push cannot undo live data", await fastPoll(controller) == nil)

        try push(age: 5)
        check("Fast poll accepts a new push", await fastPoll(controller) == 15)
        check("Fast poll skips a repeat", await fastPoll(controller) == nil)
        guard case let .snapshot(newer, .statusLine, false, .timedOut) = await poll(controller) else {
            fatalError("Timeout must retain the newer push")
        }
        check("Timeout retains newer push", newer.remainingPercent == 15)
        try push(age: 2, remaining: 8)
        check("Fast poll picks up file replacement", await fastPoll(controller) == 8)
        try push(age: 80, remaining: 39)
        check("Delayed push cannot undo a fresher push", await fastPoll(controller) == nil)

        let offline = Controller(snapshotURL: file) { .failure(.timedOut) }
        try push(age: 3600)
        guard case .snapshot(_, .statusLine, true, .timedOut) = await poll(offline) else {
            fatalError("Old bridge data must be marked stale")
        }
        check("Fast poll cannot clear stale warning", await fastPoll(offline) == nil)
        try push(age: 1900)
        check("New file with stale data ignored", await fastPoll(offline) == nil)
        try push(age: -300)
        check("Future push ignored", await fastPoll(offline) == nil)
        try push(age: 35, resetIn: 20)
        check("Expired window ignored", await fastPoll(offline) == nil)

        let settings = folder.appendingPathComponent("settings.json")
        try Controller.validateManualBridgeSettings(at: settings)
        for json in [#"{"statusLine":"custom"}"#, #"{"statusLine":{"command":"custom","enabled":false}}"#,
                     #"{"statusLine":{"type":"custom"}}"#, "invalid-json"] {
            let original = Data(json.utf8)
            try original.write(to: settings)
            let allowed = (try? Controller.validateManualBridgeSettings(at: settings)) != nil
            check("Refuse unsafe manual installation without editing settings", try !allowed && Data(contentsOf: settings) == original)
        }
        try Data("{}".utf8).write(to: settings)
        try Controller.validateManualBridgeSettings(at: settings)
        print("PASS Safe manual setup allowed for absent or empty settings")
    }
}

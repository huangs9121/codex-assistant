import CodexQuotaCore
import Foundation

@objc(QuotaTestServer)
private final class TestServer: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let id: UUID
    let source: String
    let isGroup: Bool

    init(_ source: String, group: Bool = false, id: UUID = UUID()) {
        self.id = id
        self.source = source
        self.isGroup = group
    }

    required init?(coder: NSCoder) { nil }

    func encode(with coder: NSCoder) {
        coder.encode(NSMutableString(string: id.uuidString), forKey: "uuid")
        coder.encode(isGroup ? "Subscribe" : "Trojan", forKey: "type")
        coder.encode("Same title", forKey: "title")
        if isGroup {
            coder.encode(source as NSString, forKey: "host")
            coder.encode("↑:1G,↓:5G,TOT:20G", forKey: "data")
            coder.encode(NSDate(timeIntervalSince1970: 12345), forKey: "updated")
        } else {
            coder.encode(source as NSString, forKey: "data")
        }
    }
}

enum ShadowrocketStoreTests {
    static var all: [(String, () -> Bool)] { [
        ("Shadowrocket identifies same-domain accounts through switching and disconnect", switchNode),
        ("Shadowrocket never guesses an ambiguous or unknown owner", ambiguousOwner),
        ("Shadowrocket keeps unsafe endpoints local and rejects corrupt archives", unsafeInput)
    ] }

    private static func snapshot(_ records: [TestServer]) -> ShadowrocketSnapshot? {
        let encoder = NSKeyedArchiver(requiringSecureCoding: true)
        encoder.setClassName("DLWServer", for: TestServer.self)
        encoder.encode(records, forKey: NSKeyedArchiveRootObjectKey)
        encoder.finishEncoding()
        return try? ShadowrocketSnapshot(archive: encoder.encodedData)
    }

    private static func switchNode() -> Bool {
        let a = TestServer("https://test.invalid/sub?id=1", group: true)
        let b = TestServer("https://test.invalid/sub?id=2", group: true)
        let first = TestServer(a.source), second = TestServer(b.source)
        guard let base = snapshot([second, a, first, b]),
              let row = base.subscriptions.first else { return false }
        let active = base.selecting(first.id, connected: true)
        let switched = active.selecting(second.id, connected: true)
        let off = switched.selecting(second.id, connected: false)
        return base.subscriptions.count == 2 && row.endpoint?.absoluteString == a.source
            && row.traffic?.remainingGB == 14 && row.recordedAt == Date(timeIntervalSince1970: 12345)
            && active.connected && active.activeID == a.id && switched.activeID == b.id
            && !off.connected && off.activeID == nil && off.subscriptions.count == 2
    }

    private static func ambiguousOwner() -> Bool {
        let a = TestServer("https://test.invalid/a", group: true)
        let b = TestServer("https://test.invalid/b", group: true)
        let shared = TestServer(a.source), duplicate = TestServer(b.source), orphan = TestServer("unknown")
        guard let base = snapshot([a, b, TestServer(a.source, group: true), shared, orphan,
                                   duplicate, TestServer(a.source, id: duplicate.id)]) else { return false }
        return [shared.id, duplicate.id, orphan.id, UUID(), nil].allSatisfy {
            base.selecting($0, connected: true).activeID == nil
        }
    }

    private static func unsafeInput() -> Bool {
        let inputs = ["http://test.invalid", "file:///unused", "https://user@test.invalid"]
        guard let base = snapshot(inputs.map { TestServer($0, group: true) }) else { return false }
        return base.subscriptions.count == inputs.count && base.subscriptions.allSatisfy { $0.endpoint == nil }
            && (try? ShadowrocketSnapshot(archive: Data([0, 1, 2]))) == nil
    }
}

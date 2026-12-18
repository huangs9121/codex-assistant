import Darwin
import Foundation

/// Shadowrocket's local archive is private to the app and can change between versions.
/// Decode just the grouping and usage fields. Never instantiate its application classes.
@objc(CQTrafficServerRecord) private final class TrafficServerRecord: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let id: UUID?
    let isSubscription: Bool
    let source: String?
    let name: String?
    let status: String?
    let updated: Date?

    required init?(coder: NSCoder) {
        func string(_ key: String) -> String? {
            guard coder.containsValue(forKey: key) else { return nil }
            return coder.decodeObject(of: NSString.self, forKey: key) as String?
        }
        id = string("uuid").flatMap(UUID.init(uuidString:))
        isSubscription = string("type") == "Subscribe"
        // The node's data and the subscription's host refer to the same full URL.
        // Two accounts on the same domain may have identical node names.
        source = string(isSubscription ? "host" : "data")
        name = isSubscription ? string("title") : nil
        status = isSubscription ? string("data") : nil
        updated = isSubscription && coder.containsValue(forKey: "updated")
            ? coder.decodeObject(of: NSDate.self, forKey: "updated") as Date? : nil
    }

    func encode(with coder: NSCoder) { preconditionFailure("Read-only archive") }
}

package struct ShadowrocketSnapshot: Sendable {
    package struct Subscription: Sendable {
        package let id: UUID
        package let name: String
        package let endpoint: URL?
        package let traffic: SubscriptionTraffic?
        package let recordedAt: Date?
    }

    package let subscriptions: [Subscription]
    package let connected: Bool
    package let activeID: UUID?

    private let nodeOwners: [UUID: UUID]
    package init(archive: Data) throws {
        let decoder = try NSKeyedUnarchiver(forReadingFrom: archive)
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        decoder.setClass(TrafficServerRecord.self, forClassName: "DLWServer")
        defer { decoder.finishDecoding() }
        guard let records = decoder.decodeObject(of: [NSArray.self, TrafficServerRecord.self],
                                                  forKey: NSKeyedArchiveRootObjectKey) as? [TrafficServerRecord],
              decoder.error == nil else { throw CocoaError(.coderReadCorrupt) }

        var ids = Set<UUID>()
        var owners: [String: [UUID]] = [:]
        var groups: [Subscription] = []
        for record in records where record.isSubscription {
            guard let id = record.id, ids.insert(id).inserted,
                  let source = record.source, !source.isEmpty else { continue }
            owners[source, default: []].append(id)
            let url = URL(string: source)
            let allowed = url?.scheme?.lowercased() == "https" && url?.host?.isEmpty == false
                && url?.user == nil && url?.password == nil
            let name = record.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            groups.append(Subscription(id: id,
                name: name.isEmpty || name.contains("://") ? "Shadowrocket" : name,
                endpoint: allowed ? url : nil,
                traffic: record.status.flatMap(SubscriptionTraffic.init(status:)),
                recordedAt: record.updated))
        }
        var mapping: [UUID: UUID] = [:]
        let nodes = Dictionary(grouping: records.filter { !$0.isSubscription }, by: \.id)
        for (id, entries) in nodes {
            guard let id, entries.count == 1, let source = entries.first?.source,
                  let matches = owners[source], matches.count == 1 else { continue }
            mapping[id] = matches[0]
        }
        subscriptions = groups
        nodeOwners = mapping
        connected = false
        activeID = nil
    }

    private init(_ base: Self, connected: Bool, selected: UUID?) {
        subscriptions = base.subscriptions
        nodeOwners = base.nodeOwners
        self.connected = connected
        activeID = connected ? selected.flatMap { base.nodeOwners[$0] } : nil
    }

    package func selecting(_ node: UUID?, connected: Bool) -> Self {
        Self(self, connected: connected, selected: node)
    }
}

/// Cache only the parsed groups and the node-to-group index, never the server archive.
package actor ShadowrocketStore {
    private let folder: URL
    private var cached: ShadowrocketSnapshot?
    private var modified: Date?

    package init(folder: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.liguangming.Shadowrocket")) {
        self.folder = folder
    }

    package func read() -> ShadowrocketSnapshot? {
        let archive = folder.appendingPathComponent("ServerManager")
        guard let info = try? archive.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = info.contentModificationDate, let size = info.fileSize, size <= 16 * 1024 * 1024 else {
            return nil
        }
        if cached == nil || modified != date {
            guard let bytes = try? Data(contentsOf: archive),
                  let parsed = try? ShadowrocketSnapshot(archive: bytes) else { return nil }
            cached = parsed
            modified = date
        }
        let notice = folder.appendingPathComponent("DLWServerNotify.nosync")
        let node = try? String(contentsOf: notice, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return cached?.selecting(node.flatMap(UUID.init(uuidString:)), connected: tunnelRunning())
    }

    private func tunnelRunning() -> Bool {
        // The selected UUID remains on disk after disconnect. Only the running packet
        // tunnel holds this exclusive lock. Never create, truncate or wait on the file.
        let path = folder.appendingPathComponent("tun.lock.nosync").path
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) == -1 && errno == EWOULDBLOCK
    }
}

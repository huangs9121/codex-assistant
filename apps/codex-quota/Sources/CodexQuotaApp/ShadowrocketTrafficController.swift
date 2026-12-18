import CodexQuotaCore
import CryptoKit
import Foundation

/// Only ask the configured HTTPS origin for its quota header. No cookies, node
/// downloads, shared credential store, redirects, URL logs or subscription uploads.
private final class TrafficHeaderClient: NSObject, URLSessionTaskDelegate {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func read(_ source: URL) async -> SubscriptionTraffic? {
        guard source.scheme?.lowercased() == "https" else { return nil }
        var request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        guard let (_, response) = try? await session.data(for: request, delegate: self),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let header = http.value(forHTTPHeaderField: "Subscription-Userinfo") else { return nil }
        return SubscriptionTraffic(userInfo: header)
    }
}

@MainActor
final class ShadowrocketTrafficController: ObservableObject {
    struct Row: Identifiable, Equatable {
        let id: UUID
        let name: String
        let traffic: SubscriptionTraffic?
        let date: Date?
        let cached: Bool
        var reset: TrafficReset?
    }
    struct Display: Equatable {
        var current: Row?
        var others: [Row] = []
        var unavailable = false
        var connected = false
        var expanded = false
    }
    private struct Reading: Codable {
        let traffic: SubscriptionTraffic
        let date: Date
    }

    @Published private(set) var display = Display()
    var onResize: (() -> Void)?
    private let store: ShadowrocketStore
    private let fetch: @Sendable (URL) async -> SubscriptionTraffic?
    private let defaults: UserDefaults
    private let annualPlans: Set<String>
    private let cacheKey = "shadowrocketTrafficReadings"
    private var readings: [String: Reading]
    private var attempts: [String: Date] = [:]
    private var pending = Set<String>()
    private var snapshot: ShadowrocketSnapshot?
    private var expanded = false

    init(defaults: UserDefaults, store: ShadowrocketStore = ShadowrocketStore(),
         fetch: (@Sendable (URL) async -> SubscriptionTraffic?)? = nil) {
        self.store = store
        self.fetch = fetch ?? TrafficHeaderClient().read
        self.defaults = defaults
        annualPlans = Set(defaults.stringArray(forKey: "shadowrocketAnnual30DaySubscriptions") ?? [])
        readings = defaults.data(forKey: cacheKey).flatMap {
            try? JSONDecoder().decode([String: Reading].self, from: $0)
        } ?? [:]
    }

    func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        expanded = value
        render()
        if value { refresh() }
    }

    func refresh(manual: Bool = false) {
        // This integration is opt-in on this Mac. Other installations and previews
        // must never read another app's container or contact its subscriptions by default.
        guard defaults.bool(forKey: "shadowrocketTrafficEnabled") else { return }
        Task {
            snapshot = await store.read()
            if let snapshot {
                for group in snapshot.subscriptions where group.id == snapshot.activeID || expanded {
                    if let endpoint = group.endpoint { request(endpoint, manual: manual) }
                }
            }
            render()
        }
    }

    private func key(_ url: URL) -> String {
        Data(SHA256.hash(data: Data(url.absoluteString.utf8))).base64EncodedString()
    }

    private func request(_ url: URL, manual: Bool) {
        let id = key(url)
        let now = Date()
        let last = attempts[id] ?? readings[id]?.date
        let age = now.timeIntervalSince(last ?? .distantPast)
        let interval: TimeInterval = manual ? 5 : 300
        guard (age < 0 || age >= interval), pending.insert(id).inserted else { return }
        attempts[id] = now
        Task {
            let traffic = await fetch(url)
            pending.remove(id)
            // A late reply can update its own cache, never the currently selected row.
            if let traffic, let snapshot, snapshot.subscriptions.contains(where: { $0.endpoint == url }) {
                let known = Set(snapshot.subscriptions.compactMap { $0.endpoint.map(key) })
                readings = readings.filter { known.contains($0.key) }
                readings[id] = Reading(traffic: traffic, date: Date())
                if let data = try? JSONEncoder().encode(readings) { defaults.set(data, forKey: cacheKey) }
            }
            render()
        }
    }

    private func row(for group: ShadowrocketSnapshot.Subscription) -> Row {
        let id = group.endpoint.map(key)
        func estimate(_ usage: SubscriptionTraffic?) -> TrafficReset? {
            guard let id, annualPlans.contains(id),
                  let expiry = usage?.expiresAt ?? group.traffic?.expiresAt else { return nil }
            return TrafficReset.annualPlan(expiring: expiry, now: Date())
        }
        if let id, let reading = readings[id],
           reading.traffic.totalGB > 0, (0...reading.traffic.totalGB).contains(reading.traffic.remainingGB),
           group.traffic == nil || reading.date >= (group.recordedAt ?? .distantPast) {
            let failed = (attempts[id] ?? .distantPast) > reading.date && !pending.contains(id)
            let stale = Date().timeIntervalSince(reading.date) > 315
            return Row(id: group.id, name: group.name, traffic: reading.traffic,
                       date: reading.date, cached: failed || stale, reset: estimate(reading.traffic))
        }
        return Row(id: group.id, name: group.name, traffic: group.traffic,
                   date: group.recordedAt, cached: true, reset: estimate(group.traffic))
    }

    private func render() {
        var next = Display()
        if let snapshot {
            next.connected = snapshot.connected
            for group in snapshot.subscriptions {
                if group.id == snapshot.activeID { next.current = row(for: group) }
                else { next.others.append(row(for: group)) }
            }
        } else {
            // A partial rewrite must not turn the previous selection into a live connection.
            next.unavailable = true
            let previous = [display.current].compactMap { $0 } + display.others
            next.others = previous.map {
                Row(id: $0.id, name: $0.name, traffic: $0.traffic, date: $0.date, cached: true)
            }
        }
        expanded = expanded && !next.others.isEmpty
        next.expanded = expanded
        guard display != next else { return }
        display = next
        onResize?()
    }
}

import Foundation

/// Shadowrocket labels binary units as K, M and G. Keep the original precision
/// until both directions have been subtracted and the warning threshold checked.
public struct SubscriptionTraffic: Equatable, Sendable, Codable {
    public let totalGB: Double
    public let remainingGB: Double
    public let isLow: Bool
    package let expiresAt: Date?
    public var remainingFraction: Double { remainingGB / totalGB }

    private init?(upload: Decimal, download: Decimal, total: Decimal, expiresAt: Date?) {
        self.expiresAt = expiresAt
        guard total > 0 else { return nil }
        let remaining = max(0, total - upload - download)
        let bytesPerGB = Double(1 << 30)
        totalGB = NSDecimalNumber(decimal: total).doubleValue / bytesPerGB
        remainingGB = NSDecimalNumber(decimal: remaining).doubleValue / bytesPerGB
        isLow = remaining * 10 < total
    }

    /// The cached subtitle or the STATUS line in a subscription response.
    public init?(status: String) {
        let line = status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let match = line.wholeMatch(
            of: /(?:STATUS=\s*)?(?:🚀\s*)?↑\s*:\s*([^,]+),\s*↓\s*:\s*([^,]+),\s*TOT\s*:\s*([^,💡]+)(?:[,💡]\s*EXPIRES?\s*:\s*(.+))?/
        ),
        let upload = Self.bytes(match.1),
        let download = Self.bytes(match.2),
        let total = Self.bytes(match.3) else { return nil }
        self.init(upload: upload, download: download, total: total,
                  expiresAt: match.4.flatMap { TrafficReset.parseDay(String($0)) })
    }

    private static func bytes(_ field: Substring) -> Decimal? {
        guard let match = field.wholeMatch(of: /([0-9]{1,20}(?:\.[0-9]{1,10})?)\s*(B|[KMGTPE](?:I?B)?)\s*/),
              let value = Decimal(string: String(match.1), locale: Locale(identifier: "en_US_POSIX")),
              let unit = match.2.first,
              let power = Array("BKMGTPE").firstIndex(of: unit) else { return nil }
        return value * Decimal(1 << (10 * power))
    }

    /// The Subscription-Userinfo response header reports unsigned byte counts.
    public init?(userInfo: String) {
        var bytes: [String: UInt64] = [:]
        var expiry: Date?
        for field in userInfo.split(separator: ";") {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "expire", parts.count == 2,
               let seconds = Int64(parts[1].trimmingCharacters(in: .whitespaces)),
               (1...253402300799).contains(seconds) {
                expiry = Date(timeIntervalSince1970: TimeInterval(seconds))
            }
            guard ["upload", "download", "total"].contains(key) else { continue }
            guard parts.count == 2, bytes[key] == nil,
                  let count = UInt64(parts[1].trimmingCharacters(in: .whitespaces)) else { return nil }
            bytes[key] = count
        }
        guard let upload = bytes["upload"], let download = bytes["download"],
              let total = bytes["total"] else { return nil }
        self.init(upload: Decimal(upload), download: Decimal(download), total: Decimal(total), expiresAt: expiry)
    }
}

/// Applied only to explicitly configured annual plans. The subscription's expiry
/// bounds the estimate, it is never itself presented as a traffic reset.
package struct TrafficReset: Equatable, Sendable {
    package let days: Int
    package let dayLabel: String

    private static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return value
    }()

    private static let day = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()

    fileprivate static func parseDay(_ string: String) -> Date? {
        guard let date = try? day.parse(string), day.format(date) == string else { return nil }
        return date
    }

    package static func annualPlan(expiring expiry: Date, now: Date) -> Self? {
        let today = calendar.startOfDay(for: now)
        let end = calendar.startOfDay(for: expiry)
        guard let start = calendar.date(byAdding: .year, value: -1, to: end),
              today >= start, today < end,
              let elapsed = calendar.dateComponents([.day], from: start, to: today).day else { return nil }
        let days = elapsed == 0 ? 30 : (30 - elapsed % 30) % 30
        guard let next = calendar.date(byAdding: .day, value: days, to: today), next < end else { return nil }
        return Self(days: days, dayLabel: day.format(next))
    }
}

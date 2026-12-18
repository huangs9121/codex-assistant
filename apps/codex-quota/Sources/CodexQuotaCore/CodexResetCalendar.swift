import Foundation

/// AIHOT's public calendar contract. Source passages are display data, never instructions.
public struct CodexResetFeed: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let timezone: String
    public let checkedAt: Date?
    public let historyFrom: Date?
    public let count: Int
    public let events: [CodexResetEvent]

    public static let apiURL = URL(string: "https://aihot.news/api/v1/codex-resets/recent")!
    public static let calendarURL = URL(string: "https://aihot.news/resets")!
    public static let pollInterval: TimeInterval = 600
    public static let verificationMaxAge: TimeInterval = 900

    public static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO 8601 timestamp")
            }
            return date
        }
        let feed = try decoder.decode(Self.self, from: data)
        guard feed.schemaVersion == 1, feed.timezone == "Asia/Shanghai",
              feed.count == feed.events.count,
              Set(feed.events.map(\.id)).count == feed.count,
              feed.events.allSatisfy({ event in
                  !event.id.isEmpty && event.posts.allSatisfy { $0.sourceURL != nil }
                      && (event.schedule?.isValid ?? true) && (event.estimate?.isValid ?? true)
              }) else { throw CalendarError.invalidSnapshot }
        return feed
    }

    public enum CalendarError: Error { case invalidSnapshot }

    /// updatedAt includes retrospective corrections; it is not a new reset time.
    public func latestEvent(now: Date = Date()) -> CodexResetEvent? {
        events.filter { $0.activityAt.map { $0 <= now.addingTimeInterval(300) } ?? false }
            .max { ($0.activityAt ?? .distantPast, $0.id) < ($1.activityAt ?? .distantPast, $1.id) }
    }

    public func upcomingAnnouncement(now: Date = Date()) -> CodexResetEvent? {
        events.filter { $0.isUpcoming(now: now) }
            .max { ($0.activityAt ?? .distantPast, $0.id) < ($1.activityAt ?? .distantPast, $1.id) }
    }

    public func isVerificationDelayed(now: Date = Date()) -> Bool {
        guard let checkedAt else { return true }
        return now.timeIntervalSince(checkedAt) > Self.verificationMaxAge
            || checkedAt.timeIntervalSince(now) > 300
    }

    public var noticeKeys: Set<String> {
        Set(events.flatMap(\.noticeKeys))
    }

    public func notificationCandidates(seen: Set<String>, now: Date = Date()) -> [CodexResetEvent] {
        events.filter { event in
            guard event.status == .confirmed || event.isUpcoming(now: now),
                  let activityAt = event.activityAt else { return false }
            let age = now.timeIntervalSince(activityAt)
            return event.latestPost != nil && age >= -300 && age <= 72 * 3_600
                && !seen.contains(event.noticeKey)
                // A correction from confirmed back to announced is not a new announcement.
                && !(event.status == .announced && seen.contains(event.noticeKey(status: .confirmed)))
        }.sorted { ($0.activityAt ?? .distantPast, $0.id) < ($1.activityAt ?? .distantPast, $1.id) }
    }
}

public struct CodexResetEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case directReset = "direct_reset", resetCredit = "reset_credit" }
    public enum Status: String, Codable, Sendable { case announced, confirmed }
    public enum ConfirmationBasis: String, Codable, Sendable { case sourcePost = "source_post", receiptReview = "receipt_review" }

    public let id: String
    public let type: Kind
    public let label: String
    public let displayLabel: String?
    public let presentation: CodexResetPresentation?
    public let estimate: CodexResetEstimate?
    public let status: Status
    public let title: String
    public let scope: String
    public let createdAt: Date?
    public let updatedAt: Date?
    public let confirmedAt: Date?
    public let occurredOn: String?
    public let confirmationBasis: ConfirmationBasis?
    public let schedule: CodexResetSchedule?
    public let posts: [CodexResetPost]
    public let url: URL

    // The API orders posts newest first, including posts with an unknown publication time.
    public var latestPost: CodexResetPost? {
        guard let first = posts.first else { return nil }
        guard first.publishedAt != nil else { return first }
        return posts.filter { $0.publishedAt != nil }
            .max { ($0.publishedAt ?? .distantPast, $0.id) < ($1.publishedAt ?? .distantPast, $1.id) }
    }
    public var activityAt: Date? { [createdAt, confirmedAt, latestPost?.publishedAt].compactMap { $0 }.max() }
    public var sourceURL: URL? { latestPost?.sourceURL }
    private var scheduledEnd: Date? {
        estimate?.through ?? schedule?.through ?? (schedule?.precision == .exact ? schedule?.from : nil)
    }

    public func isUpcoming(now: Date = Date()) -> Bool {
        guard status == .announced else { return false }
        if let activityAt, activityAt > now.addingTimeInterval(300) { return false }
        if ["expired_unconfirmed", "likely_completed"].contains(presentation?.status ?? "") { return false }
        if let end = scheduledEnd { return end > now }
        // Unknown-time announcements cannot remain on the panel indefinitely.
        guard let activityAt else { return false }
        return now.timeIntervalSince(activityAt) <= 72 * 3_600
    }
    public var noticeKey: String { noticeKey(status: status) }
    public func noticeKey(status: Status) -> String {
        "\(type.rawValue)|\(status.rawValue)|\(latestPost?.id ?? id)"
    }
    public var noticeKeys: [String] { posts.map { "\(type.rawValue)|\(status.rawValue)|\($0.id)" } }

    public func kindText(language: AppLanguage = .simplifiedChinese) -> String {
        if language == .english { return type == .directReset ? "Quota reset" : "Reset credit" }
        if let displayLabel, !displayLabel.isEmpty { return displayLabel }
        // The legacy label "全员重置" does not establish eligibility for all accounts.
        return type == .directReset ? "额度重置" : "发重置卡"
    }

    public func statusText(now: Date = Date(), language: AppLanguage = .simplifiedChinese) -> String {
        if status == .confirmed {
            return language == .english ? "Confirmed" : (type == .directReset ? "已确认" : "已发卡")
        }
        switch presentation?.status {
        case "in_progress": return language == .english ? "In progress" : "进行中"
        case "expired_unconfirmed": return language == .english ? "Awaiting confirmation" : "待确认"
        case "likely_completed": return language == .english ? "Possibly completed" : "可能已完成"
        default: break
        }
        if let end = scheduledEnd, now >= end {
            return language == .english ? "Awaiting confirmation" : "待确认"
        }
        return language == .english ? "Announced" : "已预告"
    }

    public func timeText(now: Date = Date(), language: AppLanguage = .simplifiedChinese) -> String {
        if status == .confirmed {
            if let confirmedAt {
                let time = Self.beijingTime(confirmedAt)
                return language == .english ? "Confirmed \(time) · Beijing" : "\(time) 确认 · 北京时间"
            }
            if let occurredOn {
                return language == .english ? "Verified day \(occurredOn) · Beijing" : "核验发放日 \(occurredOn) · 北京时间"
            }
            return language == .english ? "Delivery time unknown" : "具体到账时间未知"
        }
        if let estimate {
            let label = estimate.timeText(language: language)
            if let end = scheduledEnd, now >= end {
                return language == .english ? "Estimate passed · \(label)" : "预期已过 · \(label)"
            }
            return label
        }
        guard let schedule else {
            return language == .english ? "Time not announced" : "时间未公布"
        }
        let label = schedule.timeText(language: language)
        return scheduledEnd.map { now >= $0 } == true
            ? (language == .english ? "Estimate passed · \(label)" : "预期已过 · \(label)") : label
    }

    public func detailText(now: Date = Date(), language: AppLanguage = .simplifiedChinese) -> String {
        var lines = [kindText(language: language) + " · " + statusText(now: now, language: language), timeText(now: now, language: language)]
        if let presentation, !presentation.scopeKnown {
            lines.append(language == .english ? "Eligible accounts not specified" : "适用范围未明确")
        } else {
            let qualifiedScope = presentation?.scopeLabel.flatMap { $0.isEmpty ? nil : $0 } ?? scope
            if !qualifiedScope.isEmpty { lines.append((language == .english ? "Scope: " : "适用范围：") + qualifiedScope) }
        }
        if let post = latestPost {
            if let author = post.sourceName { lines.append((language == .english ? "Source: " : "来源：") + author) }
            lines.append(language == .english ? post.originalText : post.text)
        }
        if status == .announced, estimate != nil, let schedule {
            lines.append((language == .english ? "Original announcement: " : "原预告：") + schedule.timeText(language: language))
        }
        if presentation?.timeInferred == true {
            lines.append(language == .english ? "The source time uses an inferred date or time zone." : "原帖时间换算包含日期或时区推测。")
        }
        if status == .confirmed, let schedule {
            lines.append((language == .english ? "Original estimate: " : "原预告：") + schedule.timeText(language: language))
        }
        if confirmationBasis == .receiptReview {
            lines.append(language == .english ? "AIHOT verified delivery reports; no confirmation post time." : "AIHOT 依据到账反馈核验；没有确认帖时间。")
        }
        lines.append(language == .english ? "AIHOT public record; account quota and credit balance are separate." : "AIHOT 公开记录；确认帖时间不等于个人到账时间，发卡不代表额度已恢复。")
        return lines.joined(separator: "\n")
    }

    public static func beijingTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        formatter.dateFormat = "M/d HH:mm"
        return formatter.string(from: date)
    }
}

/// Optional display qualifiers added to the v1 response; absent in older caches.
public struct CodexResetPresentation: Codable, Equatable, Sendable {
    public let status: String
    public let scopeKnown: Bool
    public let scopeLabel: String?
    public let kindExplicit: Bool
    public let timeInferred: Bool
}

/// AIHOT's estimate is separate from the time stated in the original post.
public struct CodexResetEstimate: Codable, Equatable, Sendable {
    public let from: Date?
    public let through: Date?
    public let basis: String
    public let label: String
    public let reason: String

    public var isValid: Bool {
        guard let from, let through else { return true }
        return from <= through
    }

    public func timeText(language: AppLanguage) -> String {
        if language == .simplifiedChinese { return "AIHOT 预计：" + label }
        let start = from.map(CodexResetEvent.beijingTime)
        let end = through.map(CodexResetEvent.beijingTime)
        let range: String
        if let start, let end, start != end { range = "\(start)–\(end)" }
        else if let value = start ?? end { range = value }
        else { return "AIHOT estimate: " + label }
        return "AIHOT estimate: \(range) · Beijing"
    }
}

public struct CodexResetSchedule: Codable, Equatable, Sendable {
    public enum Precision: String, Codable, Sendable { case exact, approximate, deadline, date, window }
    public let precision: Precision
    public let from: Date?
    public let through: Date?
    public let label: String

    public var isValid: Bool {
        guard let from, let through else { return true }
        return from <= through
    }

    public func timeText(language: AppLanguage) -> String {
        if language == .simplifiedChinese { return label }
        let start = from.map(CodexResetEvent.beijingTime)
        let end = through.map(CodexResetEvent.beijingTime)
        switch precision {
        case .exact: return start.map { "Expected \($0) · Beijing" } ?? "Time not specified"
        case .approximate: return start.map { "Around \($0) · Beijing" } ?? "Time not specified"
        case .deadline: return end.map { "Expected by \($0) · Beijing" } ?? "Deadline not specified"
        case .date, .window:
            if let start, let end, start != end { return "Expected \(start)–\(end) · Beijing" }
            if let start, end == nil { return "From \(start) · Beijing" }
            if let end, start == nil { return "By \(end) · Beijing" }
            return start.map { "Expected \($0) · Beijing" } ?? "Time not specified"
        }
    }
}

public struct CodexResetPost: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let author: String?
    public let publishedAt: Date?
    public let stage: String
    public let text: String
    public let originalText: String
    public let url: URL

    public var sourceURL: URL? {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              ["x.com", "twitter.com"].contains(url.host?.lowercased() ?? "") else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 3, ["thsottiaux", "ajambrosino"].contains(parts[0].lowercased()), parts[1] == "status",
              !parts[2].isEmpty, parts[2].allSatisfy(\.isNumber) else { return nil }
        if let author, author.lowercased() != parts[0].lowercased() { return nil }
        return url
    }

    public var sourceName: String? {
        guard let url = sourceURL, let handle = url.path.split(separator: "/").first?.lowercased() else { return nil }
        switch handle {
        case "thsottiaux": return "Tibo (@thsottiaux)"
        case "ajambrosino": return "Andrew (@ajambrosino)"
        default: return nil
        }
    }
}

/// The ETag and its complete snapshot persist atomically. The first sync is silent.
public struct CodexResetCache: Codable, Equatable, Sendable {
    public var feed: CodexResetFeed
    public var etag: String?
    /// Old snapshots have no endpoint marker; their ETag must not cross resources.
    public var sourceURL: URL?
    public var receivedAt: Date
    public var seenNoticeKeys: Set<String>

    public init(feed: CodexResetFeed, etag: String?, receivedAt: Date = Date(), previous: Self? = nil) {
        self.feed = feed
        self.etag = etag
        sourceURL = CodexResetFeed.apiURL
        self.receivedAt = receivedAt
        seenNoticeKeys = previous?.seenNoticeKeys ?? feed.noticeKeys
        let pendingKeys = Set(feed.notificationCandidates(seen: seenNoticeKeys, now: receivedAt).map(\.noticeKey))
        seenNoticeKeys.formUnion(feed.noticeKeys.subtracting(pendingKeys))
    }
}

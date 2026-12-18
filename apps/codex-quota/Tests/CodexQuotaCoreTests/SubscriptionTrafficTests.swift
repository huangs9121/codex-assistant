import CodexQuotaCore
import Foundation

enum SubscriptionTrafficTests {
    static var all: [(String, () -> Bool)] { [
        ("Shadowrocket subtracts both directions using binary units", cachedSubtitles),
        ("Subscription STATUS and Userinfo agree even with different units", statusAndHeader),
        ("30-day annual plan counts calendar days through new year", countdown),
        ("Subscription reset is hidden outside the plan or without a date", noCountdown),
        ("Traffic cache from before reset support is still readable", legacyCache),
        ("Subscription traffic warns strictly below ten percent and clamps overuse", warningThreshold),
        ("Subscription traffic rejects missing, ambiguous or malformed usage", invalidTraffic)
    ] }

    private static func cachedSubtitles() -> Bool {
        let examples: [(String, Double, Double)] = [
            ("↑:128.0M,↓:256.5M,TOT:40.25G,Expire:2031-03-01", 40.25, 39.87451171875),
            ("↑:2.75G,↓:3.50G,TOT:20.00G,Expire:2031-03-02", 20, 13.75),
            ("↑:0.00K,↓:11.25G,TOT:25.50G,Expire:2031-03-03", 25.5, 14.25),
            ("STATUS=🚀↑:0.12GB,↓:1.2GB,TOT:4.00GB💡Expires:2028-01-01", 4, 2.68)
        ]
        return examples.allSatisfy { line, total, remaining in
            guard let quota = SubscriptionTraffic(status: line) else { return false }
            return quota.totalGB == total && abs(quota.remainingGB - remaining) < 1e-9
                && abs(quota.remainingFraction - remaining / total) < 1e-9 && !quota.isLow
        }
    }

    private static func statusAndHeader() -> Bool {
        let header = "Total = 1073741824; download=536870912; upload=268435456; expire=1800000000"
        guard let quota = SubscriptionTraffic(userInfo: header) else { return false }
        return quota.remainingGB == 0.25 && quota.totalGB == 1
            && quota.expiresAt == Date(timeIntervalSince1970: 1800000000)
            && SubscriptionTraffic(userInfo: "upload=268435456; download=536870912; total=1073741824")
                == SubscriptionTraffic(status: "↑: 256 MiB, ↓:0.5GB, TOT: 1GiB")
    }

    private static func countdown() -> Bool {
        let start = ISO8601DateFormatter().date(from: "2030-12-24T23:59:59+08:00")!
        let first = SubscriptionTraffic(userInfo: "upload=0;download=1;total=300;expire=1951614000")
        let second = SubscriptionTraffic(status: "↑:1G,↓:1G,TOT:3G,Expire:2031-09-28")
        guard let a = first?.expiresAt, let b = second?.expiresAt else { return false }
        let estimated = TrafficReset.annualPlan(expiring: a, now: start)
        return estimated?.days == 11 && estimated?.dayLabel == "2031-01-04"
            && TrafficReset.annualPlan(expiring: b, now: start)?.days == 3
            && TrafficReset.annualPlan(expiring: b, now: start.addingTimeInterval(1))?.days == 2
            && TrafficReset.annualPlan(expiring: b, now: start.addingTimeInterval(3*86400))?.days == 0
            && TrafficReset.annualPlan(expiring: b, now: start.addingTimeInterval(4*86400))?.days == 29
    }

    private static func noCountdown() -> Bool {
        let now = ISO8601DateFormatter().date(from: "2030-12-24T06:00:00Z")!
        let raw = "↑:1G,↓:1G,TOT:3G,Expire:"
        let invalid = SubscriptionTraffic(status: raw + "2027-02-31")
        let missing = SubscriptionTraffic(userInfo: "upload=0;download=1;total=300;expire=0")
        return invalid?.remainingGB == 1 && invalid?.expiresAt == nil && missing?.expiresAt == nil
            && TrafficReset.annualPlan(expiring: now, now: now) == nil
            && TrafficReset.annualPlan(expiring: now.addingTimeInterval(86400), now: now) == nil
            && TrafficReset.annualPlan(expiring: now.addingTimeInterval(400*86400), now: now) == nil
    }

    private static func legacyCache() -> Bool {
        let data = Data(#"{"totalGB":300,"remainingGB":42,"isLow":false}"#.utf8)
        let old = try? JSONDecoder().decode(SubscriptionTraffic.self, from: data)
        return old?.remainingGB == 42 && old?.expiresAt == nil
    }

    private static func warningThreshold() -> Bool {
        let exact = SubscriptionTraffic(status: "↑:0.1G,↓:0.8G,TOT:1G")
        let low = SubscriptionTraffic(userInfo: "upload=1; download=900; total=1000")
        let over = SubscriptionTraffic(userInfo: "upload=18446744073709551615; download=10; total=20")
        return exact?.isLow == false && low?.isLow == true
            && over?.isLow == true && over?.remainingGB == 0 && over?.remainingFraction == 0
    }

    private static func invalidTraffic() -> Bool {
        let statuses = [
            "↓:5G,TOT:20G", "↑:-3G,↓:5G,TOT:20G", "↑:0.2G,↓:NaNG,TOT:20G",
            "↑:0.2G,↓:5G,TOT:infG", "↑:0G,↓:5G,TOT:0G", "↑:3x,↓:5G,TOT:20G",
            "↑:1G,↓:5G,TOT:20G,TOT:30G"
        ]
        let headers = [
            "download=0; total=100", "upload=0; download=-1; total=20",
            "upload=0; download=1; total=0", "upload=0; download=1; total=2; total=3",
            "upload=0; download=1; total=18446744073709551616"
        ]
        return statuses.allSatisfy { SubscriptionTraffic(status: $0) == nil }
            && headers.allSatisfy { SubscriptionTraffic(userInfo: $0) == nil }
    }
}

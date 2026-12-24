import Foundation

public enum PlanInfo {
    public static func normalizedName(_ rawValue: String?) -> String? {
        switch normalizedRawValue(rawValue) {
        case "prolite", "pro", "promax": "Pro"
        case "plus": "Plus"
        case "go": "Go"
        case "free": "Free"
        case "team": "Team"
        case "business", "self_serve_business_prolite", "self_serve_business_usage_based": "Business"
        case "enterprise", "ent26", "enterprise_cbp_usage_based", "enterprise_cbp_automation": "Enterprise"
        case "edu", "edu_plus", "edu_pro": "Edu"
        case "education": "Education"
        default: nil
        }
    }

    public static func normalizedBadgeName(_ rawValue: String?) -> String? {
        switch normalizedRawValue(rawValue) {
        case "prolite": "Pro 100"
        case "pro": "Pro 200"
        case "promax": "Pro 500"
        case "self_serve_business_prolite": "Business Premium"
        case "enterprise_cbp_automation": "Enterprise (Automation)"
        case "edu_plus": "Edu Plus"
        case "edu_pro": "Edu Pro"
        default: normalizedName(rawValue)
        }
    }

    private static func normalizedRawValue(_ rawValue: String?) -> String? {
        rawValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

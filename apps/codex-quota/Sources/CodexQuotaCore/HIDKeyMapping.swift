import Foundation

public struct HIDKeyMappingPair: Codable, Equatable, Hashable, Sendable {
    public static let keyboardUsagePagePrefix: UInt64 = 0x7_0000_0000
    // AppleVendorTopCase (0xFF) KeyboardFn (0x03), the hardware Fn / Globe usage on macOS.
    public static let functionKeyUsage: UInt64 = 0xFF_0000_0003

    public let sourceUsage: UInt64
    public let destinationUsage: UInt64

    public init(sourceUsage: UInt64, destinationUsage: UInt64) {
        self.sourceUsage = sourceUsage
        self.destinationUsage = destinationUsage
    }
}

public enum HIDKeyMapping {
    private static let keyCodeToKeyboardUsage: [UInt16: UInt64] = [
        // ANSI letters and digits (Carbon HIToolbox Events.h -> IOHIDUsageTables.h page 0x07)
        0: 0x04, 1: 0x16, 2: 0x07, 3: 0x09, 4: 0x0B, 5: 0x0A, 6: 0x1D, 7: 0x1B,
        8: 0x06, 9: 0x19, 10: 0x64, 11: 0x05, 12: 0x14, 13: 0x1A, 14: 0x08, 15: 0x15,
        16: 0x1C, 17: 0x17, 18: 0x1E, 19: 0x1F, 20: 0x20, 21: 0x21, 22: 0x23, 23: 0x22,
        24: 0x2E, 25: 0x26, 26: 0x24, 27: 0x2D, 28: 0x25, 29: 0x27, 30: 0x30, 31: 0x12,
        32: 0x18, 33: 0x2F, 34: 0x0C, 35: 0x13, 36: 0x28, 37: 0x0F, 38: 0x0D, 39: 0x34,
        40: 0x0E, 41: 0x33, 42: 0x31, 43: 0x36, 44: 0x38, 45: 0x11, 46: 0x10, 47: 0x37,
        48: 0x2B, 49: 0x2C, 50: 0x35, 51: 0x2A, 53: 0x29,
        // Function & keypad keys
        64: 0x6C, 65: 0x63, 67: 0x55, 69: 0x57, 71: 0x53, 75: 0x54, 76: 0x58, 78: 0x56,
        79: 0x6D, 80: 0x6E, 81: 0x67, 82: 0x62, 83: 0x59, 84: 0x5A, 85: 0x5B, 86: 0x5C,
        87: 0x5D, 88: 0x5E, 89: 0x5F, 90: 0x6F, 91: 0x60, 92: 0x61, 93: 0x89, 94: 0x87,
        95: 0x85, 96: 0x3E, 97: 0x3F, 98: 0x40, 99: 0x3C, 100: 0x41, 101: 0x42, 102: 0x91,
        103: 0x44, 104: 0x90, 105: 0x68, 106: 0x6B, 107: 0x69, 109: 0x43,
        // ContextualMenu (Menu / Application), F12, F15, navigation & arrow keys
        110: 0x65, 111: 0x45, 113: 0x6A, 114: 0x49, 115: 0x4A, 116: 0x4B, 117: 0x4C,
        118: 0x3D, 119: 0x4D, 120: 0x3B, 121: 0x4E, 122: 0x3A, 123: 0x50, 124: 0x4F,
        125: 0x51, 126: 0x52
    ]

    public static func hidUsage(forKeyCode keyCode: UInt16) -> UInt64? {
        if keyCode == 63 { return HIDKeyMappingPair.functionKeyUsage }
        guard let usage = keyCodeToKeyboardUsage[keyCode] else { return nil }
        return HIDKeyMappingPair.keyboardUsagePagePrefix | usage
    }

    /// The dedicated Menu key can act as a hardware Fn / Globe key. HID cannot
    /// distinguish modifiers, so keep letters, function keys and other shortcuts
    /// at the event tap where Command-A, Shift-A, etc. still match exactly.
    public static func desiredMappings(for activeRules: [KeyMappingRule]) -> [HIDKeyMappingPair] {
        let menuKeyCode: UInt16 = 110
        var useMenuAsFn = false
        for rule in activeRules where rule.isEnabled && rule.isComplete {
            if case let .modifierTap(keys, _) = rule.trigger, keys.contains(63) { return [] }
            guard case let .shortcut(source) = rule.trigger, source.keyCode == menuKeyCode else { continue }
            // An explicit modified Menu shortcut also needs event-level matching.
            guard source.flags == 0, rule.target?.isFunctionKey == true else { return [] }
            useMenuAsFn = true
        }
        guard useMenuAsFn, let source = hidUsage(forKeyCode: menuKeyCode) else { return [] }
        return [HIDKeyMappingPair(sourceUsage: source, destinationUsage: HIDKeyMappingPair.functionKeyUsage)]
    }

    /// Merges our desired HID pairs with existing system `UserKeyMapping` entries while
    /// preserving any third-party mappings and cleanly removing our previous ones.
    public static func mergedSystemMappings(
        existing: [HIDKeyMappingPair],
        previouslyOwned: [HIDKeyMappingPair],
        desired: [HIDKeyMappingPair]
    ) -> [HIDKeyMappingPair] {
        let ownedSet = Set(previouslyOwned)
        var merged = existing.filter { !ownedSet.contains($0) }
        for pair in desired where !merged.contains(pair) {
            merged.append(pair)
        }
        return merged
    }
}

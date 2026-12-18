import Foundation
import CodexQuotaCore

enum KeyMappingTests {
    static let source = KeyMappingShortcut(keyCode: 40, flags: KeyboardShortcut.controlFlag)
    static let target = KeyMappingShortcut(keyCode: 8, flags: KeyboardShortcut.commandFlag)
    static var rule: KeyMappingRule { .init(trigger: .shortcut(source), target: target) }
    static var all: [(name: String, run: () -> Bool)] { [
        ("Fn target and modifier gesture are valid while ordinary modifier keys stay invalid", {
            let fn = KeyMappingShortcut(keyCode: 63, flags: 0)
            return fn.isValid && fn.isFunctionKey && fn.displayString.contains("Fn")
                && !KeyMappingTrigger.shortcut(fn).isValid
                && KeyMappingTrigger.modifierTap(keyCodes: [63], tapCount: 1).isValid
                && !KeyMappingShortcut(keyCode: 55, flags: 0).isValid
                && !KeyMappingShortcut(keyCode: 63, flags: KeyboardShortcut.commandFlag).isValid
        }),
        ("multiple mapping rules select the matching source", {
            var engine = KeyMappingEngine()
            let second = KeyMappingRule(trigger: .shortcut(.init(keyCode: 0, flags: 0)), target: .init(keyCode: 11, flags: 0))
            return engine.process(phase: .down, keyCode: 40, flags: source.flags, rules: [second, rule]) == target
                && engine.process(phase: .down, keyCode: 0, flags: 0, rules: [second, rule]) == second.target
        }),
        ("key release and repeats retain the pressed mapping after configuration changes", {
            var engine = KeyMappingEngine()
            guard engine.process(phase: .down, keyCode: 40, flags: source.flags, rules: [rule]) == target else { return false }
            return engine.process(phase: .down, keyCode: 40, flags: 0, isRepeat: true, rules: []) == target
                && engine.process(phase: .up, keyCode: 40, flags: 0, rules: []) == target
                && engine.pressed.isEmpty
        }),
        ("unmatched held keys cannot begin mapping halfway through", {
            var engine = KeyMappingEngine()
            guard engine.process(phase: .down, keyCode: 40, flags: 0, rules: [rule]) == nil,
                  engine.process(phase: .down, keyCode: 40, flags: source.flags, isRepeat: true, rules: [rule]) == nil else { return false }
            _ = engine.process(phase: .up, keyCode: 40, flags: 0, rules: [rule])
            return engine.process(phase: .down, keyCode: 40, flags: source.flags, rules: [rule]) == target
        }),
        ("generated mapped keys bypass chained mappings", {
            var engine = KeyMappingEngine()
            let chain = KeyMappingRule(trigger: .shortcut(target), target: source)
            return engine.process(phase: .down, keyCode: 8, flags: target.flags, isGenerated: true, rules: [chain]) == nil
                && engine.pressed.isEmpty
        }),
        ("disabled and incomplete rows are inert", {
            var engine = KeyMappingEngine(); var disabled = rule; disabled.isEnabled = false
            return engine.process(phase: .down, keyCode: 40, flags: source.flags,
                                  rules: [disabled, .init(trigger: .shortcut(source)), .init()]) == nil
        }),
        ("caps lock and device flags do not change shortcut matching", {
            var engine = KeyMappingEngine()
            return engine.process(phase: .down, keyCode: 40, flags: source.flags | (1 << 16) | 1, rules: [rule]) == target
        }),
        ("overlapping modifier taps and duplicate chords report conflicts", {
            let first = KeyMappingRule(trigger: .modifierTap(keyCodes: [54, 55], tapCount: 2), target: target)
            let overlap = KeyMappingRule(trigger: .modifierTap(keyCodes: [55], tapCount: 1), target: target)
            var disabled = rule; disabled.isEnabled = false
            return KeyMappingRule.conflictingRule(for: overlap, in: [first]) != nil
                && KeyMappingRule.conflictingRule(for: rule, in: [rule]) != nil
                && KeyMappingRule.conflictingRule(for: disabled, in: [rule]) == nil
                && KeyMappingRule.conflictingRule(for: first, in: [first]) == nil
        }),
        ("stop returns every held target exactly once", {
            var engine = KeyMappingEngine()
            _ = engine.process(phase: .down, keyCode: 40, flags: source.flags, rules: [rule])
            return engine.releaseAll() == [target] && engine.releaseAll().isEmpty
                && engine.process(phase: .up, keyCode: 40, flags: 0, rules: [rule]) == nil
        }),
        ("mapping storage round trip preserves gestures and empty rows", {
            let rules = [rule, KeyMappingRule(trigger: .modifierTap(keyCodes: [55], tapCount: 2), target: target, note: "Codex"), .init()]
            guard let data = try? JSONEncoder().encode(rules) else { return false }
            return (try? JSONDecoder().decode([KeyMappingRule].self, from: data)) == rules
        }),
        ("only dedicated Menu may use HID, all other shortcuts keep modifier matching", {
            (UInt16(0)...126).allSatisfy { keyCode in
                let toFn = KeyMappingRule(trigger: .shortcut(.init(keyCode: keyCode, flags: 0)),
                                          target: .init(keyCode: 63, flags: 0))
                return HIDKeyMapping.desiredMappings(for: [toFn]).isEmpty == (keyCode != 110)
            }
        }),
        ("HID planner selects unmodified Menu to Fn", {
            let menuToFn = KeyMappingRule(trigger: .shortcut(.init(keyCode: 110, flags: 0)), target: .init(keyCode: 63, flags: 0))
            let chordToFn = KeyMappingRule(trigger: .shortcut(.init(keyCode: 46, flags: KeyboardShortcut.controlFlag)), target: .init(keyCode: 63, flags: 0))
            let disabled = KeyMappingRule(trigger: .shortcut(.init(keyCode: 111, flags: 0)), target: .init(keyCode: 63, flags: 0), isEnabled: false)
            let expected = [HIDKeyMappingPair(sourceUsage: 0x7_0000_0065, destinationUsage: 0xFF_0000_0003)]
            return HIDKeyMapping.hidUsage(forKeyCode: 110) == 0x7_0000_0065
                && HIDKeyMapping.hidUsage(forKeyCode: 63) == 0xFF_0000_0003
                && HIDKeyMapping.desiredMappings(for: [menuToFn, chordToFn, disabled, rule]) == expected
        }),
        ("HID planner skips keys shared with modified shortcuts or chained Fn tap rules", {
            let menuToFn = KeyMappingRule(trigger: .shortcut(.init(keyCode: 110, flags: 0)), target: .init(keyCode: 63, flags: 0))
            let cmdMenu = KeyMappingRule(trigger: .shortcut(.init(keyCode: 110, flags: KeyboardShortcut.commandFlag)), target: target)
            let fnTap = KeyMappingRule(trigger: .modifierTap(keyCodes: [63], tapCount: 1), target: target)
            return HIDKeyMapping.desiredMappings(for: [menuToFn, cmdMenu]).isEmpty
                && HIDKeyMapping.desiredMappings(for: [menuToFn, fnTap]).isEmpty
        }),
        ("HID merge preserves third-party mappings while updating and clearing owned entries", {
            let thirdParty = HIDKeyMappingPair(sourceUsage: 0x7_0000_0039, destinationUsage: 0x7_0000_0029)
            let menuToFn = HIDKeyMappingPair(sourceUsage: 0x7_0000_0065, destinationUsage: 0xFF_0000_0003)
            let f12ToFn = HIDKeyMappingPair(sourceUsage: 0x7_0000_0045, destinationUsage: 0xFF_0000_0003)
            let applied = HIDKeyMapping.mergedSystemMappings(existing: [thirdParty], previouslyOwned: [], desired: [menuToFn])
            let updated = HIDKeyMapping.mergedSystemMappings(existing: applied, previouslyOwned: [menuToFn], desired: [f12ToFn])
            let idempotent = HIDKeyMapping.mergedSystemMappings(existing: updated, previouslyOwned: [f12ToFn], desired: [f12ToFn])
            let cleared = HIDKeyMapping.mergedSystemMappings(existing: idempotent, previouslyOwned: [f12ToFn], desired: [])
            return applied == [thirdParty, menuToFn]
                && updated == [thirdParty, f12ToFn]
                && idempotent == [thirdParty, f12ToFn]
                && cleared == [thirdParty]
        })
    ] }
}

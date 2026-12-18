import AppKit
import IOKit.hid
import CodexQuotaCore

private final class FakeHIDKeyMappingBackend: HIDKeyMappingBackend {
    var stored: [HIDKeyMappingPair]
    var writeCount = 0
    var failReads = false
    var failWrites = false
    private var environmentHandler: (() -> Void)?
    var monitoring: Bool { environmentHandler != nil }
    var registrations = 0

    init(initial: [HIDKeyMappingPair] = []) {
        self.stored = initial
    }

    func readMappings() -> [HIDKeyMappingPair]? { failReads ? nil : stored }

    @discardableResult
    func writeMappings(_ mappings: [HIDKeyMappingPair]) -> Bool {
        writeCount += 1
        if failWrites { return false }
        stored = mappings
        return true
    }

    func setOnEnvironmentChange(_ handler: (() -> Void)?) {
        if handler != nil { registrations += 1 }
        environmentHandler = handler
    }

    func simulateEnvironmentChange() {
        environmentHandler?()
    }
}

@main
struct KeyMappingControllerChecks {
    static func main() {
        let suite = "CodexQuotaKeyMappingChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var failures: [String] = []
        var checks = 0
        func check(_ name: String, _ result: Bool) {
            checks += 1
            if !result { failures.append(name) }
            print("\(result ? "PASS" : "FAIL") \(name)")
        }
        let thirdPartyHID = HIDKeyMappingPair(sourceUsage: 0x7_0000_0039, destinationUsage: 0x7_0000_0029)
        let fakeHID = FakeHIDKeyMappingBackend(initial: [thirdPartyHID])
        defaults.set(true, forKey: DoubleCommandTapController.isEnabledDefaultsKey)
        ModifierTapGesture(keyCodes: [55], tapCount: 2).save(to: defaults)
        DoubleCommandTapShortcut(keyCode: 8, flags: [.maskControl, .maskCommand]).save(to: defaults)
        defaults.set(Data([1, 2, 3]), forKey: "mouseGestureRules")
        var posted: [CGEvent] = []
        let controller = DoubleCommandTapController(defaults: defaults, eventSink: { posted.append($0) }, hidBackend: fakeHID)
        check("initializing the controller does not start keyboard monitoring", fakeHID.registrations == 0)
        let migrated = controller.rules
        check("legacy source and target migrate without altering right-click rules",
              migrated.count == 1 && migrated[0].trigger == .modifierTap(keyCodes: [55], tapCount: 2)
              && migrated[0].target == .init(keyCode: 8, flags: KeyboardShortcut.controlFlag | KeyboardShortcut.commandFlag)
              && controller.isEnabled && defaults.data(forKey: "mouseGestureRules") == Data([1, 2, 3]))
        func event(_ code: UInt16, _ type: CGEventType, _ flags: CGEventFlags = []) -> CGEvent {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown)!
            event.type = type; event.flags = flags
            return event
        }
        for flags: CGEventFlags in [[.maskCommand], [], [.maskCommand], []] {
            _ = controller.handle(type: .flagsChanged, event: event(55, .flagsChanged, flags))
        }
        check("migrated double modifier posts one marked down-up pair",
              posted.map(\.type) == [.keyDown, .keyUp]
              && posted.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == DoubleCommandTapController.syntheticEventMarker })
        let target = KeyMappingShortcut(keyCode: 8, flags: KeyboardShortcut.commandFlag)
        let chord = KeyMappingRule(trigger: .shortcut(.init(keyCode: 40, flags: KeyboardShortcut.controlFlag)), target: target)
        let chain = KeyMappingRule(trigger: .shortcut(target), target: .init(keyCode: 0, flags: 0))
        DoubleCommandTapController.saveRules([chord, chain], to: defaults); controller.reloadGesture()
        let down = event(40, .keyDown, .maskControl)
        down.keyboardSetUnicodeString(stringLength: 1, unicodeString: [0x006b])
        _ = controller.handle(type: .keyDown, event: down)
        check("real controller rewrites chord and marks it against recursion",
              down.getIntegerValueField(.keyboardEventKeycode) == 8 && down.flags == .maskCommand)
        check("mapped event carries the target character instead of the source", NSEvent(cgEvent: down)?.charactersIgnoringModifiers == "c")
        _ = controller.handle(type: .keyDown, event: down)
        check("mapped output does not trigger a second mapping", down.getIntegerValueField(.keyboardEventKeycode) == 8)
        let up = event(40, .keyUp)
        DoubleCommandTapController.saveRules([], to: defaults); controller.reloadGesture()
        _ = controller.handle(type: .keyUp, event: up)
        check("paired key up survives removed rules and released modifiers",
              up.getIntegerValueField(.keyboardEventKeycode) == 8 && up.flags == .maskCommand)
        check("empty mapping list survives controller restart", DoubleCommandTapController(defaults: defaults, hidBackend: FakeHIDKeyMappingBackend()).rules.isEmpty)
        DoubleCommandTapController.saveRules([chord], to: defaults); controller.reloadGesture()
        _ = controller.handle(type: .keyDown, event: event(40, .keyDown, .maskControl))
        posted.removeAll(); controller.setRecording(true)
        let recordingKey = event(40, .keyDown, .maskControl)
        _ = controller.handle(type: .keyDown, event: recordingKey)
        check("recording releases held target and bypasses source keys", posted.count == 1
              && posted[0].type == .keyUp && recordingKey.getIntegerValueField(.keyboardEventKeycode) == 40)
        controller.setRecording(false); controller.isEnabled = false
        let disabledKey = event(40, .keyDown, .maskControl)
        _ = controller.handle(type: .keyDown, event: disabledKey)
        check("master switch bypasses mappings", disabledKey.getIntegerValueField(.keyboardEventKeycode) == 40)
        controller.isEnabled = true
        let menuToFnHID = HIDKeyMappingPair(sourceUsage: 0x7_0000_0065, destinationUsage: 0xFF_0000_0003)
        let fnRule = KeyMappingRule(trigger: .shortcut(.init(keyCode: 110, flags: 0)), target: .init(keyCode: 63, flags: 0))
        DoubleCommandTapController.saveRules([fnRule], to: defaults); controller.reloadGesture()
        controller.startForTesting()
        check("starting a valid Menu to Fn mapping enables device monitoring", fakeHID.monitoring)
        check("running Menu to Fn installs HID UserKeyMapping while preserving third-party entries",
              fakeHID.stored == [thirdPartyHID, menuToFnHID] && controller.activeHIDMappings == [menuToFnHID])
        controller.setRecording(true)
        check("recording suspends keyboard monitoring", !fakeHID.monitoring)
        check("recording temporarily removes owned HID mapping so physical Menu can be recorded",
              fakeHID.stored == [thirdPartyHID] && controller.activeHIDMappings.isEmpty)
        controller.setRecording(false)
        check("resuming an eligible mapping reopens keyboard monitoring", fakeHID.monitoring && fakeHID.registrations == 2)
        check("ending recording restores owned HID mapping",
              fakeHID.stored == [thirdPartyHID, menuToFnHID] && controller.activeHIDMappings == [menuToFnHID])
        fakeHID.stored = [thirdPartyHID]
        fakeHID.simulateEnvironmentChange()
        check("wake or keyboard reconnect reapplies owned HID mapping",
              fakeHID.stored == [thirdPartyHID, menuToFnHID])
        posted.removeAll()
        let fnDown = event(110, .keyDown)
        let downResult = controller.handle(type: .keyDown, event: fnDown)
        check("CGEventTap Fn fallback swallows source keyDown and posts a fresh marked flagsChanged press",
              downResult == nil && posted.count == 1
              && posted[0].type == .flagsChanged
              && posted[0].getIntegerValueField(.keyboardEventKeycode) == 63
              && posted[0].flags == .maskSecondaryFn
              && posted[0].getIntegerValueField(.eventSourceUserData) == DoubleCommandTapController.syntheticEventMarker)
        let repeatedFn = event(110, .keyDown)
        repeatedFn.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        check("held Fn does not emit repeat presses", controller.handle(type: .keyDown, event: repeatedFn) == nil && posted.count == 1)
        let duringFn = event(12, .keyDown)
        _ = controller.handle(type: .keyDown, event: duringFn)
        check("held Fn remains present on subsequent keyboard events", duringFn.flags.contains(.maskSecondaryFn))
        _ = controller.handle(type: .keyUp, event: event(12, .keyUp))
        posted.removeAll()
        let fnUp = event(110, .keyUp)
        let upResult = controller.handle(type: .keyUp, event: fnUp)
        check("Menu release swallows keyUp and posts a fresh flagsChanged release",
              upResult == nil && posted.count == 1
              && posted[0].type == .flagsChanged
              && posted[0].getIntegerValueField(.keyboardEventKeycode) == 63
              && posted[0].flags.isEmpty)
        _ = controller.handle(type: .keyDown, event: event(110, .keyDown))
        posted.removeAll(); controller.stop()
        check("stopping disables keyboard monitoring", !fakeHID.monitoring)
        check("stopping mapping releases held Fn and clears owned HID mapping",
              posted.count == 1 && posted[0].type == .flagsChanged && posted[0].flags.isEmpty
              && fakeHID.stored == [thirdPartyHID] && controller.activeHIDMappings.isEmpty)
        controller.startForTesting()
        let staleBackend = FakeHIDKeyMappingBackend(initial: [thirdPartyHID, menuToFnHID])
        defaults.set(false, forKey: DoubleCommandTapController.isEnabledDefaultsKey)
        _ = DoubleCommandTapController(defaults: defaults, hidBackend: staleBackend)
        check("disabled relaunch does not open keyboard devices", staleBackend.registrations == 0)
        check("disabled relaunch cleans up persisted HID mapping left by an unclean exit",
              staleBackend.stored == [thirdPartyHID])
        defaults.set(true, forKey: DoubleCommandTapController.isEnabledDefaultsKey)
        let fnTap = KeyMappingRule(trigger: .modifierTap(keyCodes: [63], tapCount: 1), target: .init(keyCode: 8, flags: KeyboardShortcut.commandFlag))
        DoubleCommandTapController.saveRules([fnTap], to: defaults); controller.reloadGesture(); posted.removeAll()
        _ = controller.handle(type: .flagsChanged, event: event(63, .flagsChanged, .maskSecondaryFn))
        _ = controller.handle(type: .flagsChanged, event: event(63, .flagsChanged))
        check("switching to gesture rules stops keyboard monitoring", !fakeHID.monitoring)
        check("physical Fn can be used as a source gesture", posted.map(\.type) == [.keyDown, .keyUp])
        let capture = KeyMappingShortcut(keyCode: 0xFFFC, flags: 0)
        check("system action is a valid target but never a physical trigger", capture.isValidTarget && !KeyMappingTrigger.shortcut(capture).isValid)
        let captureRule = KeyMappingRule(trigger: .shortcut(.init(keyCode: 110, flags: 0)), target: capture)
        DoubleCommandTapController.saveRules([captureRule], to: defaults); controller.reloadGesture(); posted.removeAll()
        _ = controller.handle(type: .keyDown, event: event(110, .keyDown))
        let repeatCapture = event(110, .keyDown); repeatCapture.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        _ = controller.handle(type: .keyDown, event: repeatCapture)
        _ = controller.handle(type: .keyUp, event: event(110, .keyUp)); controller.stop()
        check("selection screenshot emits exactly one Control Command Shift 4 pair", posted.count == 2 && posted.map(\.type) == [.keyDown, .keyUp] && posted.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 21 && $0.flags == [.maskControl, .maskCommand, .maskShift] })
        let sourceKey = kIOHIDKeyboardModifierMappingSrcKey
        let destinationKey = kIOHIDKeyboardModifierMappingDstKey
        let standard = [sourceKey: NSNumber(value: thirdPartyHID.sourceUsage),
                        destinationKey: NSNumber(value: thirdPartyHID.destinationUsage)]
        let invalid: [[String: NSNumber]] = [
            [sourceKey: 1], [sourceKey: 1, destinationKey: 2, "unknown": 3],
            [sourceKey: -1, destinationKey: 2], [sourceKey: 1, destinationKey: 2.5],
            [sourceKey: NSNumber(value: true), destinationKey: 2]
        ]
        check("a NULL HID property is unavailable, only an explicit empty table is empty",
              SystemHIDKeyMappingBackend.decodeMappings(nil) == nil
              && SystemHIDKeyMappingBackend.decodeMappings([] as [[String: NSNumber]]) == [])
        check("system mapping decoder preserves integer usages and rejects any lossy conversion",
              SystemHIDKeyMappingBackend.decodeMappings([standard]) == [thirdPartyHID]
              && invalid.allSatisfy { SystemHIDKeyMappingBackend.decodeMappings([standard, $0]) == nil })

        let ownerKey = DoubleCommandTapController.appliedHIDMappingsDefaultsKey
        func exerciseHID(_ backend: FakeHIDKeyMappingBackend, rules: [KeyMappingRule] = [fnRule],
                         _ test: (DoubleCommandTapController) -> Void) {
            defaults.removeObject(forKey: ownerKey)
            DoubleCommandTapController.saveRules(rules, to: defaults)
            let subject = DoubleCommandTapController(defaults: defaults, eventSink: { _ in }, hidBackend: backend)
            subject.startForTesting()
            test(subject)
            subject.stop()
        }

        let idle = FakeHIDKeyMappingBackend(initial: [thirdPartyHID])
        exerciseHID(idle, rules: [chord]) { _ in idle.simulateEnvironmentChange() }
        check("no HID target leaves third-party mappings untouched", idle.writeCount == 0)
        check("non-HID rules never start keyboard monitoring", idle.registrations == 0)
        let letterRule = KeyMappingRule(trigger: .shortcut(.init(keyCode: 0, flags: 0)), target: .init(keyCode: 63, flags: 0))
        let letters = FakeHIDKeyMappingBackend()
        DoubleCommandTapController.saveRules([letterRule], to: defaults)
        posted.removeAll()
        let letterController = DoubleCommandTapController(defaults: defaults, eventSink: { posted.append($0) }, hidBackend: letters)
        letterController.startForTesting()
        for flags: CGEventFlags in [[.maskCommand], [.maskShift], [.maskAlternate], [.maskControl]] {
            _ = letterController.handle(type: .keyDown, event: event(0, .keyDown, flags))
            _ = letterController.handle(type: .keyUp, event: event(0, .keyUp, flags))
        }
        check("A to Fn preserves modified A shortcuts without global HID remapping",
              letters.writeCount == 0 && letters.registrations == 0 && posted.isEmpty)
        _ = letterController.handle(type: .keyDown, event: event(0, .keyDown))
        _ = letterController.handle(type: .keyUp, event: event(0, .keyUp))
        check("unmodified A still posts the Fn press and release", posted.map(\.type) == [.flagsChanged, .flagsChanged]
              && posted.map(\.flags) == [.maskSecondaryFn, []])
        letterController.stop()
        let unreadable = FakeHIDKeyMappingBackend(initial: [thirdPartyHID])
        unreadable.failReads = true
        exerciseHID(unreadable) { subject in
            check("read failures prevent writes and ownership claims", unreadable.writeCount == 0
                  && subject.activeHIDMappings.isEmpty && defaults.data(forKey: ownerKey) == nil)
            check("failed reads do not start monitoring", unreadable.registrations == 0)
            unreadable.failReads = false
            subject.startForTesting()
            check("a successful retry can start monitoring", unreadable.monitoring
                  && unreadable.stored == [thirdPartyHID, menuToFnHID])
        }
        for failure in ["read", "write"] {
            let waking = FakeHIDKeyMappingBackend()
            exerciseHID(waking) { subject in
                let installed = waking.stored == [menuToFnHID] && waking.monitoring
                waking.stored = []
                waking.failReads = failure == "read"
                waking.failWrites = failure == "write"
                waking.simulateEnvironmentChange()
                let waiting = waking.monitoring && waking.stored.isEmpty && subject.activeHIDMappings.isEmpty
                waking.failReads = false
                waking.failWrites = false
                waking.simulateEnvironmentChange()
                check("reconnect restores owned mapping after a transient wake \(failure) failure",
                      installed && waiting && waking.stored == [menuToFnHID] && subject.activeHIDMappings == [menuToFnHID])
            }
        }
        let inherited = FakeHIDKeyMappingBackend(initial: [thirdPartyHID, menuToFnHID])
        exerciseHID(inherited) { subject in
            inherited.simulateEnvironmentChange()
            subject.setRecording(true)
            subject.setRecording(false)
        }
        check("identical external mappings are never claimed or removed", inherited.writeCount == 0
              && inherited.stored == [thirdPartyHID, menuToFnHID])
        let menuToEscape = HIDKeyMappingPair(sourceUsage: menuToFnHID.sourceUsage, destinationUsage: thirdPartyHID.destinationUsage)
        let conflict = FakeHIDKeyMappingBackend(initial: [menuToEscape])
        exerciseHID(conflict) { subject in
            check("a third-party mapping for the same source wins", conflict.writeCount == 0
                  && conflict.stored == [menuToEscape] && subject.activeHIDMappings.isEmpty)
        }
        let ambiguous = FakeHIDKeyMappingBackend(initial: [thirdPartyHID, thirdPartyHID])
        exerciseHID(ambiguous) { _ in }
        check("ambiguous mapping tables are never rewritten", ambiguous.writeCount == 0)
        let f12Rule = KeyMappingRule(trigger: .shortcut(.init(keyCode: 111, flags: 0)), target: .init(keyCode: 63, flags: 0))
        let f12ToFnHID = HIDKeyMappingPair(sourceUsage: 0x7_0000_0045, destinationUsage: menuToFnHID.destinationUsage)
        let mixed = FakeHIDKeyMappingBackend(initial: [f12ToFnHID])
        exerciseHID(mixed, rules: [fnRule, f12Rule]) { subject in
            let owned = defaults.data(forKey: ownerKey).flatMap { try? JSONDecoder().decode([HIDKeyMappingPair].self, from: $0) }
            check("only newly installed mappings are persisted as owned", owned == [menuToFnHID]
                  && mixed.stored == [f12ToFnHID, menuToFnHID])
            mixed.failReads = true
            subject.setRecording(true)
            check("failed cleanup reads retain ownership for retry", mixed.writeCount == 1 && defaults.data(forKey: ownerKey) != nil)
            mixed.failReads = false
        }
        check("a later cleanup preserves the identical external mapping", mixed.stored == [f12ToFnHID]
              && defaults.data(forKey: ownerKey) == nil)
        let replaced = FakeHIDKeyMappingBackend()
        exerciseHID(replaced) { subject in
            replaced.stored = [menuToEscape]
            replaced.simulateEnvironmentChange()
            check("reconnect respects a replacement by another app", replaced.writeCount == 1
                  && replaced.stored == [menuToEscape] && defaults.data(forKey: ownerKey) == nil)
        }
        let unwritable = FakeHIDKeyMappingBackend(initial: [thirdPartyHID])
        unwritable.failWrites = true
        exerciseHID(unwritable) { subject in
            check("failed writes do not start monitoring", unwritable.registrations == 0)
            check("failed writes do not claim ownership", subject.activeHIDMappings.isEmpty
                  && defaults.data(forKey: ownerKey) == nil && unwritable.stored == [thirdPartyHID])
        }
        print("\(checks - failures.count)/\(checks) controller checks passed; no events posted to desktop")
        exit(failures.isEmpty ? 0 : 1)
    }
}

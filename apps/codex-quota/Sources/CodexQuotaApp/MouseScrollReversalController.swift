import AppKit
import CoreGraphics
import CodexQuotaCore

final class MouseScrollReversalController {
    static let isEnabledDefaultsKey = "mouseScrollReversalEnabled"

    private let defaults: UserDefaults
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: Self.isEnabledDefaultsKey) }
        set { defaults.set(newValue, forKey: Self.isEnabledDefaultsKey) }
    }

    var isAccessibilityTrusted: Bool {
        SystemPrivacyAccess.isAccessibilityTrusted
    }

    var isRunning: Bool {
        eventTap != nil
    }

    @discardableResult
    func startIfPermitted() -> Bool {
        guard isAccessibilityTrusted else {
            stop()
            return false
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
            return true
        }

        let mask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.handleEvent,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        self.eventTap = eventTap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    func requestAccessibilityPermission() {
        _ = SystemPrivacyAccess.requestAccessibilityPermission()
    }

    func stop() {
        guard let eventTap else {
            return
        }
        CGEvent.tapEnable(tap: eventTap, enable: false)
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        self.eventTap = nil
        runLoopSource = nil
    }

    func openAccessibilitySettings() {
        _ = SystemPrivacyAccess.openSettings(for: .accessibility)
    }

    private static let handleEvent: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let controller = Unmanaged<MouseScrollReversalController>
            .fromOpaque(userInfo)
            .takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap = controller.eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .scrollWheel else {
            return Unmanaged.passUnretained(event)
        }

        let shouldReverse = MouseScrollReversal.shouldReverseVerticalAxis(
            isContinuous: event.getIntegerValueField(.scrollWheelEventIsContinuous)
        )

        guard shouldReverse else {
            return Unmanaged.passUnretained(event)
        }

        let delta1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let fixedPt1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let point1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)

        // DeltaAxis updates the derived point and fixed-point values internally, so it
        // must be written first. Preserve the fixed-point value before the point value.
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -delta1)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixedPt1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -point1)
        return Unmanaged.passUnretained(event)
    }
}

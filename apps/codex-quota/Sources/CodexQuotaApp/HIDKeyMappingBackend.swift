import AppKit
import CodexQuotaCore
import Foundation
import IOKit
import IOKit.hid

protocol HIDKeyMappingBackend: AnyObject {
    func readMappings() -> [HIDKeyMappingPair]?
    @discardableResult
    func writeMappings(_ mappings: [HIDKeyMappingPair]) -> Bool
    func setOnEnvironmentChange(_ handler: (() -> Void)?)
}

final class SystemHIDKeyMappingBackend: NSObject, HIDKeyMappingBackend {
    private let client: IOHIDEventSystemClient
    private var onEnvironmentChange: (() -> Void)?
    private var isObservingWake = false
    private var hidManager: IOHIDManager?
    private var pendingNotifyWorkItem: DispatchWorkItem?
    private var delayedWakeWorkItem: DispatchWorkItem?
    private var isMonitoringDevices = false

    override init() {
        client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        super.init()
    }

    deinit {
        stopMonitoring()
    }

    func readMappings() -> [HIDKeyMappingPair]? {
        guard let raw = IOHIDEventSystemClientCopyProperty(client, kIOHIDUserKeyUsageMapKey as CFString) else {
            return []
        }
        return Self.decodeMappings(raw)
    }

    // The system setter replaces the entire table. Reject unrecognized records
    // instead of dropping fields or entries while converting to mapping pairs.
    static func decodeMappings(_ raw: Any) -> [HIDKeyMappingPair]? {
        guard let array = raw as? [[String: NSNumber]] else { return nil }
        func usage(_ value: NSNumber?) -> UInt64? {
            guard let value, CFGetTypeID(value) == CFNumberGetTypeID(),
                  !CFNumberIsFloatType(value) else { return nil }
            return UInt64(exactly: value)
        }
        var pairs: [HIDKeyMappingPair] = []
        for entry in array {
            guard entry.count == 2,
                  let src = usage(entry[kIOHIDKeyboardModifierMappingSrcKey]),
                  let dst = usage(entry[kIOHIDKeyboardModifierMappingDstKey]) else { return nil }
            pairs.append(HIDKeyMappingPair(sourceUsage: src, destinationUsage: dst))
        }
        return pairs
    }

    @discardableResult
    func writeMappings(_ mappings: [HIDKeyMappingPair]) -> Bool {
        let payload: [[String: NSNumber]] = mappings.map { pair in
            [
                kIOHIDKeyboardModifierMappingSrcKey: NSNumber(value: pair.sourceUsage),
                kIOHIDKeyboardModifierMappingDstKey: NSNumber(value: pair.destinationUsage)
            ]
        }
        return IOHIDEventSystemClientSetProperty(client, kIOHIDUserKeyUsageMapKey as CFString, payload as CFArray)
    }

    func setOnEnvironmentChange(_ handler: (() -> Void)?) {
        onEnvironmentChange = handler
        if handler == nil {
            stopMonitoring()
        } else {
            startMonitoringIfNeeded()
        }
    }

    private func startMonitoringIfNeeded() {
        if !isObservingWake {
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(handleWorkspaceWake(_:)),
                name: NSWorkspace.didWakeNotification,
                object: nil
            )
            isObservingWake = true
        }
        guard !isMonitoringDevices else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.deviceMatchedCallback, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult == kIOReturnSuccess {
            hidManager = manager
            isMonitoringDevices = true
        } else {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        }
    }

    private func stopMonitoring() {
        pendingNotifyWorkItem?.cancel()
        pendingNotifyWorkItem = nil
        delayedWakeWorkItem?.cancel()
        delayedWakeWorkItem = nil
        if isObservingWake {
            NSWorkspace.shared.notificationCenter.removeObserver(
                self,
                name: NSWorkspace.didWakeNotification,
                object: nil
            )
            isObservingWake = false
        }
        if let hidManager {
            IOHIDManagerRegisterDeviceMatchingCallback(hidManager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(hidManager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(hidManager, IOOptionBits(kIOHIDOptionsTypeNone))
            self.hidManager = nil
        }
        isMonitoringDevices = false
    }

    @objc private func handleWorkspaceWake(_ notification: Notification) {
        scheduleEnvironmentChange(includeDelayedWakeRetry: true)
    }

    private func scheduleEnvironmentChange(includeDelayedWakeRetry: Bool = false) {
        pendingNotifyWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onEnvironmentChange?()
        }
        pendingNotifyWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)

        if includeDelayedWakeRetry {
            delayedWakeWorkItem?.cancel()
            let retry = DispatchWorkItem { [weak self] in
                self?.onEnvironmentChange?()
            }
            delayedWakeWorkItem = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: retry)
        }
    }

    private static let deviceMatchedCallback: IOHIDDeviceCallback = { context, _, _, _ in
        guard let context else { return }
        let backend = Unmanaged<SystemHIDKeyMappingBackend>.fromOpaque(context).takeUnretainedValue()
        backend.scheduleEnvironmentChange()
    }
}

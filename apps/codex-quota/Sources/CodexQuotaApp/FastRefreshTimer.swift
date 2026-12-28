import Foundation

/// Share one main-run-loop timer between short-lived jobs. Re-evaluating
/// demand must not push the next tick back while a job is still active.
@MainActor
final class FastRefreshTimer {
    private let tick: () -> Void
    private(set) var timer: Timer?
    private var retryStarted: TimeInterval?
    private(set) var retryOnNormalTick = false

    init(tick: @escaping () -> Void) {
        self.tick = tick
    }

    func update(retryPermissions: Bool, menuTraffic: Bool, settings: Bool, protectingTasks: Bool,
                uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // A user can leave access denied indefinitely. After an initial grace
        // period, share the 15s status check instead of waking just for a retry.
        if !retryPermissions { retryStarted = nil }
        else if retryStarted == nil { retryStarted = uptime }
        let interactive = menuTraffic || settings || protectingTasks
        retryOnNormalTick = !interactive && retryStarted.map { uptime - $0 >= 30 } == true
        guard interactive || (retryPermissions && !retryOnNormalTick) else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.tick() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        retryStarted = nil
        retryOnNormalTick = false
        timer?.invalidate()
        timer = nil
    }
}

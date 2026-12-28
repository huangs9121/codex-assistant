import Foundation
import Testing
@testable import CodexQuotaApp

@Suite(.serialized) @MainActor
struct RefreshPolicyTests {
    @Test func idleStopsAndEachDemandStartsOneSharedTimer() throws {
        var ticks = 0
        let refresh = FastRefreshTimer { ticks += 1 }
        defer { refresh.stop() }
        for mask in 0..<16 {
            refresh.update(retryPermissions: mask & 1 != 0, menuTraffic: mask & 2 != 0,
                           settings: mask & 4 != 0, protectingTasks: mask & 8 != 0)
            if mask == 0 {
                #expect(refresh.timer == nil)
                continue
            }
            let timer = try #require(refresh.timer)
            #expect(timer.isValid && timer.timeInterval == 2)
            #expect(timer.tolerance > 0 && timer.tolerance <= 0.25)
            timer.fire()
            #expect(ticks == mask)
            refresh.update(retryPermissions: false, menuTraffic: false, settings: false, protectingTasks: false)
            #expect(!timer.isValid && refresh.timer == nil)
            timer.fire()
            #expect(ticks == mask)
        }
    }

    @Test func onlyVisibleOptedInTrafficAndLiveSettingsNeedFastUpdates() throws {
        let suite = "CodexQuota.RefreshPolicy.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StatusPanelModel(defaults: defaults)
        #expect(!model.needsTrafficRefresh(menuVisible: true))
        defaults.set(true, forKey: "shadowrocketTrafficEnabled")
        #expect(!model.needsTrafficRefresh(menuVisible: false))
        #expect(model.needsTrafficRefresh(menuVisible: true))
        let livePages = QuickToolsPanelController.Page.allCases.filter { $0.needsPeriodicRefresh }
        #expect(livePages == [.general, .scrollReversal, .rightClickGesture, .globalShortcut, .quota])
    }

    @Test func overlappingDemandDoesNotPostponeOrDuplicateATick() throws {
        let refresh = FastRefreshTimer {}
        defer { refresh.stop() }
        refresh.update(retryPermissions: true, menuTraffic: false, settings: false, protectingTasks: false)
        let timer = try #require(refresh.timer)
        let deadline = timer.fireDate
        refresh.update(retryPermissions: true, menuTraffic: true, settings: true, protectingTasks: true)
        refresh.update(retryPermissions: false, menuTraffic: false, settings: false, protectingTasks: true)
        #expect(refresh.timer === timer)
        #expect(timer.fireDate == deadline)
        refresh.stop()
        #expect(!timer.isValid && refresh.timer == nil)
    }

    @Test func sleepAssertionAloneDrivesFastChecksAndReleasesThemOnCompletionOrFailure() async throws {
        // No system assertions or display requests in this test.
        for succeeds in [true, false] {
            var released: [UInt32] = []
            let sleep = DisplaySleepController(displaySleep: { succeeds }, acquireAssertion: { 101 },
                                               releaseAssertion: { released.append($0) })
            let refresh = FastRefreshTimer {}
            var transitions: [Bool] = []
            sleep.onActivityChange = { [weak sleep] in
                guard let sleep else { return }
                transitions.append(sleep.isActive)
                refresh.update(retryPermissions: false, menuTraffic: false, settings: false,
                               protectingTasks: sleep.isActive)
            }
            defer { sleep.stop(); refresh.stop() }
            sleep.update(hasRunningTasks: true)
            do {
                try await sleep.start()
                #expect(succeeds)
                #expect(refresh.timer?.isValid == true)
                sleep.update(hasRunningTasks: true)
                #expect(refresh.timer?.isValid == true)
                sleep.update(hasRunningTasks: false)
            } catch DisplaySleepController.Failure.display {
                #expect(!succeeds)
            }
            #expect(transitions == [true, false])
            #expect(released == [101])
            #expect(refresh.timer == nil)
        }
    }
}

extension RefreshPolicyTests {
    @Test func permissionRetryFallsBackToTheOrdinaryTickWhenHidden() throws {
        let refresh = FastRefreshTimer {}
        defer { refresh.stop() }
        func update(_ t: TimeInterval, retry: Bool = true, settings: Bool = false) {
            refresh.update(retryPermissions: retry, menuTraffic: false, settings: settings,
                           protectingTasks: false, uptime: t)
        }
        update(10)
        let timer = try #require(refresh.timer)
        update(39)
        #expect(refresh.timer === timer)
        update(40)
        #expect(!timer.isValid && refresh.timer == nil && refresh.retryOnNormalTick)
        update(50)
        #expect(refresh.timer == nil && refresh.retryOnNormalTick)
        update(55, settings: true)
        #expect(refresh.timer != nil && !refresh.retryOnNormalTick)
        update(62, retry: false)
        #expect(refresh.timer == nil && !refresh.retryOnNormalTick)
        update(90)
        #expect(refresh.timer != nil && !refresh.retryOnNormalTick)
    }
}

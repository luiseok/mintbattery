import AppKit
import Foundation
@testable import Measurement
import ServiceManagement
import Testing
@testable import MintBattery
@testable import Monitoring

/// Stands in for the login item of the app. No test may touch the real one.
@MainActor final class FakeLoginItem: LoginItem {
    struct Refused: Error {}
    var status: SMAppService.Status
    /// What a successful registration gives.
    var statusAfterRegistering = SMAppService.Status.enabled
    var refuses = false
    private(set) var calls: [String] = []

    init(_ status: SMAppService.Status = .notRegistered) { self.status = status }

    func register() throws {
        calls.append("register")
        if refuses { throw Refused() }
        status = statusAfterRegistering
    }

    func unregister() throws {
        calls.append("unregister")
        if refuses { throw Refused() }
        status = .notRegistered
    }
}

struct LifecycleRulesTests {
    private let korean = Locale(identifier: "ko_KR")

    private func battery(charge: Int? = 85, cycles: Int? = 109) throws -> BatteryReading {
        var reading = try #require(BatteryReading(macProperties: ["DesignCapacity": 6_250]))
        reading.chargePercent = charge
        reading.cycleCount = cycles
        return reading
    }

    private func health(_ percent: Double, _ origin: HealthValue.Origin = .os) -> HealthValue {
        HealthValue(percent: percent, origin: origin, checkedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func closingHidesDockOnlyWithMenuBar() {
        #expect(LifecycleRules.onLastWindowClosed(menuBarEnabled: true) == .hideDockIcon)
        #expect(LifecycleRules.onLastWindowClosed(menuBarEnabled: false) == .quit)
    }

    @Test func loginLaunchStaysInMenuBar() {
        #expect(!LifecycleRules.opensWindowAtLaunch(launchedAtLogin: true))
        #expect(LifecycleRules.opensWindowAtLaunch(launchedAtLogin: false))
    }

    @Test func launchAtLoginNeedsMenuBar() {
        #expect(LifecycleRules.canLaunchAtLogin(menuBarEnabled: true))
        #expect(!LifecycleRules.canLaunchAtLogin(menuBarEnabled: false))
    }

    @Test func menuBarText() throws {
        func text(_ items: Set<MenuBarItem>, _ battery: BatteryReading?, _ health: HealthValue?) -> String? {
            LifecycleRules.menuBarText(items: items, battery: battery, health: health, locale: korean)
        }
        let all = Set(MenuBarItem.allCases)
        #expect(text(all, try battery(), health(92)) == "85%, 92%, 109회")
        #expect(text([.cycles, .charge], try battery(), health(92)) == "85%, 109회")
        #expect(text([.charge], try battery(), health(92)) == "85%")
        #expect(text(all, try battery(charge: nil), nil) == "109회")
        #expect(text(all, try battery(), health(93.71, .estimated)) == "85%, 94% (추정), 109회")
        #expect(text([], try battery(), health(92)) == nil)
        #expect(text([.health], try battery(), nil) == nil)
        #expect(text(all, nil, nil) == nil)
    }

    @Test func menuBarDescriptionNamesTheValues() throws {
        func description(_ items: Set<MenuBarItem>, _ battery: BatteryReading?) -> String {
            LifecycleRules.menuBarDescription(items: items, battery: battery, health: health(92), locale: korean)
        }
        #expect(
            description(Set(MenuBarItem.allCases), try battery())
                == "민트배터리, 충전량 85%, 성능 최대치 92%, 사이클 수 109회")
        #expect(description([.charge], nil) == "민트배터리")
    }
}

@MainActor struct AppLifecycleTests {
    private let defaults = TestDefaults()
    private let loginItem = FakeLoginItem()
    private let settings: AppSettings
    private let launchAtLogin: LaunchAtLogin
    private let lifecycle: AppLifecycle
    private let actions = Actions()

    @MainActor private final class Actions {
        private var all: [AppLifecycle.Action] = []
        func add(_ action: AppLifecycle.Action) { all.append(action) }
        /// Those since the last call.
        func take() -> [AppLifecycle.Action] {
            defer { all = [] }
            return all
        }
    }

    init() {
        settings = AppSettings(defaults.suite)
        launchAtLogin = LaunchAtLogin(loginItem)
        lifecycle = AppLifecycle(settings: settings, launchAtLogin: launchAtLogin, perform: actions.add)
    }

    @Test func closingTheLastWindowHidesTheDockIcon() {
        lifecycle.windowOpened(.main)
        #expect(actions.take() == [.showDockIcon])
        lifecycle.windowOpened(.settings)
        lifecycle.windowClosed(.main)
        #expect(actions.take() == [])
        lifecycle.windowClosed(.settings)
        #expect(actions.take() == [.hideDockIcon])
        lifecycle.windowOpened(.main)
        #expect(actions.take() == [.showDockIcon])
    }

    /// Showing an open window again, such as a minimized one, must not count it twice.
    @Test func showingAnOpenWindowChangesNothing() {
        lifecycle.windowOpened(.main)
        lifecycle.windowOpened(.main)
        #expect(actions.take() == [.showDockIcon])
        lifecycle.windowClosed(.main)
        #expect(actions.take() == [.hideDockIcon])
    }

    @Test func withoutMenuBarItemTheLastWindowQuits() {
        lifecycle.windowOpened(.main)
        lifecycle.windowOpened(.settings)
        _ = actions.take()
        lifecycle.setMenuBarItem(shown: false)
        lifecycle.windowClosed(.settings)
        #expect(actions.take() == [])
        lifecycle.windowClosed(.main)
        #expect(actions.take() == [.quit])
    }

    /// As after dragging it out of the menu bar. The app must never run unseen.
    @Test func losingTheMenuBarItemWithoutAWindowQuits() {
        lifecycle.setMenuBarItem(shown: false)
        #expect(actions.take() == [.quit])
        #expect(!settings.showsMenuBarItem)
    }

    @Test func switchingTheMenuBarItemOffEndsTheLaunchAtLogin() {
        lifecycle.windowOpened(.settings)
        launchAtLogin.set(true)
        #expect(launchAtLogin.isOn)
        lifecycle.setMenuBarItem(shown: false)
        #expect(loginItem.status == .notRegistered)
        #expect(!launchAtLogin.isOn)
        lifecycle.setMenuBarItem(shown: true)
        #expect(settings.showsMenuBarItem)
        #expect(loginItem.calls == ["register", "unregister"])
    }

    @Test func aRegistrationWaitingForApprovalIsAlsoEnded() {
        loginItem.status = .requiresApproval
        lifecycle.setMenuBarItem(shown: false)
        #expect(loginItem.calls == ["unregister"])
    }

    @Test func nothingIsUnregisteredThatWasNotRegistered() {
        lifecycle.setMenuBarItem(shown: false)
        loginItem.status = .notFound
        lifecycle.setMenuBarItem(shown: true)
        lifecycle.setMenuBarItem(shown: false)
        #expect(loginItem.calls == [])
    }

    @Test func launchShowsTheWindowUnlessAtLogin() {
        lifecycle.launched(atLogin: false)
        #expect(actions.take() == [.showMainWindow])
        lifecycle.launched(atLogin: true)
        #expect(!actions.take().contains(.showMainWindow))
    }

    /// Possible if the login item could not be removed, or was added in System Settings.
    @Test func loginLaunchWithoutMenuBarItemQuits() {
        settings.showsMenuBarItem = false
        loginItem.status = .enabled
        lifecycle.launched(atLogin: true)
        #expect(actions.take() == [.quit])
        #expect(loginItem.calls == ["unregister"])
    }

    @Test func launchEventTellsWhetherItIsAtLogin() {
        func event(_ id: AEEventID, _ data: AEKeyword?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(
                eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if let data {
                event.setParam(NSAppleEventDescriptor(enumCode: data), forKeyword: AEKeyword(keyAEPropData))
            }
            return event
        }
        #expect(AppLifecycle.isLaunchAtLogin(event(AEEventID(kAEOpenApplication), keyAELaunchedAsLogInItem)))
        #expect(!AppLifecycle.isLaunchAtLogin(event(AEEventID(kAEOpenApplication), keyAELaunchedAsServiceItem)))
        #expect(!AppLifecycle.isLaunchAtLogin(event(AEEventID(kAEOpenApplication), nil)))
        #expect(!AppLifecycle.isLaunchAtLogin(event(AEEventID(kAEReopenApplication), keyAELaunchedAsLogInItem)))
        #expect(!AppLifecycle.isLaunchAtLogin(nil))
    }
}

@MainActor struct LaunchAtLoginTests {
    @Test func switchFollowsTheRegistration() {
        let item = FakeLoginItem()
        let launch = LaunchAtLogin(item)
        #expect(!launch.isOn)
        launch.set(true)
        #expect(launch.isOn)
        #expect(launch.problem == nil)
        launch.set(false)
        #expect(!launch.isOn)
        #expect(launch.problem == nil)
        #expect(item.calls == ["register", "unregister"])
    }

    @Test func failureGoesBackToTheRealState() {
        let item = FakeLoginItem()
        let launch = LaunchAtLogin(item)
        item.refuses = true
        launch.set(true)
        #expect(!launch.isOn)
        #expect(launch.problem == .cannotTurnOn)

        item.status = .enabled
        launch.refresh()
        #expect(launch.isOn)
        #expect(launch.problem == nil)
        launch.set(false)
        #expect(launch.isOn)
        #expect(launch.problem == .cannotTurnOff)
        item.refuses = false
        launch.set(false)
        #expect(launch.problem == nil)
    }

    /// Registering then throws or not; only the status counts.
    @Test(arguments: [false, true]) func neededApprovalIsTold(refuses: Bool) {
        let item = FakeLoginItem(refuses ? .requiresApproval : .notRegistered)
        item.refuses = refuses
        item.statusAfterRegistering = .requiresApproval
        let launch = LaunchAtLogin(item)
        launch.set(true)
        #expect(!launch.isOn)
        #expect(launch.problem == .needsApproval)
    }

    @Test func changeInSystemSettingsIsNoticed() {
        let item = FakeLoginItem(.enabled)
        let launch = LaunchAtLogin(item)
        #expect(launch.isOn)
        item.status = .requiresApproval
        launch.refresh()
        #expect(!launch.isOn)
        #expect(launch.problem == .needsApproval)
        item.status = .enabled
        launch.refresh()
        #expect(launch.isOn)
        #expect(launch.problem == nil)
        #expect(item.calls == [])
    }
}

import Observation
import ServiceManagement

/// The login item of the app. Tests use another one: the real one changes the system.
@MainActor protocol LoginItem {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItem {}

/// The switch for the launch at login. It always shows what the system says, which the user can
/// also change in System Settings.
@MainActor @Observable final class LaunchAtLogin {
    enum Problem { case needsApproval, cannotTurnOn, cannotTurnOff }

    private(set) var isOn = false
    private(set) var problem: Problem?
    private let item: any LoginItem

    init(_ item: any LoginItem) {
        self.item = item
        refresh()
    }

    func refresh() {
        let status = item.status
        isOn = status == .enabled
        switch problem {
        case _ where status == .requiresApproval: problem = .needsApproval
        case .cannotTurnOn where !isOn, .cannotTurnOff where isOn: break   // still true
        default: problem = nil
        }
    }

    func set(_ isOn: Bool) {
        // The status tells more than the error, which also comes when only an approval is missing.
        if isOn { try? item.register() } else { try? item.unregister() }
        problem = isOn ? .cannotTurnOn : .cannotTurnOff
        refresh()
    }

    /// Also ends a registration that waits for approval.
    func remove() {
        if [.enabled, .requiresApproval].contains(item.status) { set(false) }
    }
}

import AppKit
import Combine
import ServiceManagement

enum LaunchPresentation: String {
    case window
    case background
}

enum StatusClickAction {
    case togglePresentation
    case openMenu

    static func resolve(event: NSEvent.EventType?, modifiers: NSEvent.ModifierFlags) -> Self {
        if event == .rightMouseUp || (event == .leftMouseUp && modifiers.contains(.control)) {
            return .openMenu
        }
        return .togglePresentation
    }
}

protocol LoginItemManaging: Sendable {
    var status: SMAppService.Status { get }
    func setRegistered(_ enabled: Bool) throws
}

struct SystemLoginItem: LoginItemManaging {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func setRegistered(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled { try service.register() }
        else { try service.unregister() }
    }
}

@MainActor
final class AppPreferences: ObservableObject {
    @Published private(set) var launchPresentation: LaunchPresentation
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published private(set) var updatingLoginItem = false
    @Published private(set) var loginError: String?

    private let defaults: UserDefaults
    private let service: any LoginItemManaging
    private let loginQueue = DispatchQueue(label: "local.SpatialBridge.login-item", qos: .userInitiated)
    private static let presentationKey = "launchPresentation"

    init(defaults: UserDefaults = .standard, service: any LoginItemManaging = SystemLoginItem()) {
        self.defaults = defaults
        self.service = service
        if let stored = defaults.string(forKey: Self.presentationKey),
           let mode = LaunchPresentation(rawValue: stored) {
            launchPresentation = mode
        } else {
            // Version 0.3 saved the current presentation after every toggle.
            // Carry that choice forward once as the default for future launches.
            launchPresentation = defaults.bool(forKey: "backgroundMode") ? .background : .window
            defaults.set(launchPresentation.rawValue, forKey: Self.presentationKey)
        }
    }

    func setLaunchPresentation(_ mode: LaunchPresentation) {
        guard launchPresentation != mode else { return }
        launchPresentation = mode
        defaults.set(mode.rawValue, forKey: Self.presentationKey)
    }

    var loginRequested: Bool { Self.registered(loginStatus) }
    private static func registered(_ status: SMAppService.Status) -> Bool {
        status == .enabled || status == .requiresApproval
    }

    func refreshLoginStatus() {
        guard !updatingLoginItem else { return }
        loginStatus = service.status
    }

    func setLoginRequested(_ enabled: Bool) {
        guard !updatingLoginItem else { return }
        refreshLoginStatus()
        loginError = nil
        guard enabled != loginRequested else { return }
        updatingLoginItem = true
        let service = service
        loginQueue.async { [weak self] in
            let result = Result { try service.setRegistered(enabled) }
            let status = service.status
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loginStatus = status
                self.updatingLoginItem = false
                guard Self.registered(status) != enabled else { return }
                let detail: String
                if case .failure(let error) = result { detail = error.localizedDescription }
                else { detail = "macOS пока не подтвердила изменение." }
                self.loginError = "Не удалось изменить автозапуск. " + detail
            }
        }
    }
}

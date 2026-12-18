import AppKit
import ServiceManagement
import XCTest
@testable import SpatialBridge

private final class TestLoginItem: LoginItemManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var current: SMAppService.Status
    private var calls: [Bool] = []
    let enabledResult: SMAppService.Status
    let shouldFail: Bool

    init(status: SMAppService.Status = .notRegistered, enabledResult: SMAppService.Status = .enabled,
         shouldFail: Bool = false) {
        self.current = status
        self.enabledResult = enabledResult
        self.shouldFail = shouldFail
    }

    var status: SMAppService.Status { lock.withLock { current } }
    var requests: [Bool] { lock.withLock { calls } }
    func changeOutsideApplication(_ next: SMAppService.Status) { lock.withLock { current = next } }
    func setRegistered(_ enabled: Bool) throws {
        try lock.withLock {
            calls.append(enabled)
            if shouldFail { throw NSError(domain: "LoginItem.Test", code: 1) }
            current = enabled ? enabledResult : .notRegistered
        }
    }
}

final class PreferenceTests: XCTestCase {
    private func isolatedDefaults() -> (String, UserDefaults) {
        let name = "SpatialBridge.Checks." + UUID().uuidString
        return (name, UserDefaults(suiteName: name)!)
    }

    @MainActor
    private func settle(_ model: AppPreferences) async throws {
        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000
        while model.updatingLoginItem && DispatchTime.now().uptimeNanoseconds < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(model.updatingLoginItem)
    }

    @MainActor
    func testFreshInstallStartsInWindowWithoutChangingLoginItems() {
        let (name, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let service = TestLoginItem()
        let settings = AppPreferences(defaults: defaults, service: service)
        settings.refreshLoginStatus()
        XCTAssertEqual(settings.launchPresentation, .window)
        XCTAssertFalse(settings.loginRequested)
        XCTAssertTrue(service.requests.isEmpty)
    }

    @MainActor
    func testPreviousBackgroundModeIsMigratedOnlyOnce() {
        let (name, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "backgroundMode")
        let settings = AppPreferences(defaults: defaults)
        XCTAssertEqual(settings.launchPresentation, .background)
        defaults.set(false, forKey: "backgroundMode")
        XCTAssertEqual(AppPreferences(defaults: defaults).launchPresentation, .background)
        settings.setLaunchPresentation(.window)
        defaults.set(true, forKey: "backgroundMode")
        XCTAssertEqual(AppPreferences(defaults: defaults).launchPresentation, .window)
    }

    @MainActor
    func testLaunchModePersistedIndependentlyOfTheActualLoginItem() {
        let (name, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let service = TestLoginItem(status: .enabled)
        let settings = AppPreferences(defaults: defaults, service: service)
        settings.setLaunchPresentation(.background)
        settings.refreshLoginStatus()
        XCTAssertTrue(settings.loginRequested)
        XCTAssertTrue(service.requests.isEmpty)
        XCTAssertEqual(AppPreferences(defaults: defaults).launchPresentation, .background)
    }

    @MainActor
    func testRegisterAndUnregisterAreCoalescedAndBasedOnSystemState() async throws {
        let (name, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let service = TestLoginItem()
        let settings = AppPreferences(defaults: defaults, service: service)
        settings.setLoginRequested(true)
        XCTAssertTrue(settings.updatingLoginItem)
        settings.setLoginRequested(true)
        try await settle(settings)
        settings.setLoginRequested(true)
        XCTAssertTrue(settings.loginRequested)
        settings.setLoginRequested(false)
        try await settle(settings)
        XCTAssertFalse(settings.loginRequested)
        XCTAssertEqual(service.requests, [true, false])
    }

    @MainActor
    func testPendingApprovalIsVisibleAndCanBeCancelled() async throws {
        let (name, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppPreferences(defaults: defaults, service: TestLoginItem(enabledResult: .requiresApproval))
        settings.setLoginRequested(true)
        try await settle(settings)
        XCTAssertEqual(settings.loginStatus, .requiresApproval)
        XCTAssertTrue(settings.loginRequested)
        XCTAssertNil(settings.loginError)
        settings.setLoginRequested(false)
        try await settle(settings)
        XCTAssertEqual(settings.loginStatus, .notRegistered)
    }

    @MainActor
    func testRegistrationFailureAndExternalChangesDoNotLeaveAFalseCheckmark() async throws {
        let (name, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let service = TestLoginItem(shouldFail: true)
        let settings = AppPreferences(defaults: defaults, service: service)
        settings.setLoginRequested(true)
        try await settle(settings)
        XCTAssertFalse(settings.loginRequested)
        XCTAssertTrue(settings.loginError != nil)
        service.changeOutsideApplication(.enabled)
        settings.refreshLoginStatus()
        XCTAssertTrue(settings.loginRequested)
        service.changeOutsideApplication(.notRegistered)
        settings.refreshLoginStatus()
        XCTAssertFalse(settings.loginRequested)
    }

    func testLeftAndAccessibleActivationToggleAndRightAndControlClickOpenMenu() {
        XCTAssertEqual(StatusClickAction.resolve(event: .leftMouseUp, modifiers: []), .togglePresentation)
        XCTAssertEqual(StatusClickAction.resolve(event: nil, modifiers: []), .togglePresentation)
        XCTAssertEqual(StatusClickAction.resolve(event: .rightMouseUp, modifiers: []), .openMenu)
        XCTAssertEqual(StatusClickAction.resolve(event: .leftMouseUp, modifiers: .control), .openMenu)
        XCTAssertEqual(StatusClickAction.resolve(event: .leftMouseUp, modifiers: .shift), .togglePresentation)
    }
}

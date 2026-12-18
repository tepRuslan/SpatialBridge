import AppKit

@main
struct SpatialBridgeApp {
    @MainActor static func main() {
        let preferences = AppPreferences()
        let app = NSApplication.shared
        app.setActivationPolicy(preferences.launchPresentation == .background ? .accessory : .regular)
        let delegate = BridgeAppDelegate(preferences: preferences)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

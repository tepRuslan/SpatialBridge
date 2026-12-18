import AppKit
import Foundation

/// Development-only app. The GUI session supplies the real Core Audio output.
@main
struct AudioCheckRunner {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let text = NSTextField(wrappingLabelWithString: "Проверяю захват и воспроизведение тихого стереосигнала…")
        text.frame = NSRect(x: 20, y: 20, width: 390, height: 44)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 84),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Проверка Spatial Bridge"
        window.contentView?.addSubview(text)
        window.center()
        window.makeKeyAndOrderFront(nil)
        let bundle = Bundle.main.bundleURL
        DispatchQueue.global(qos: .userInitiated).async {
            _ = AudioPathCheck.execute(appURL: bundle)
            DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
        }
        withExtendedLifetime(window) { app.run() }
    }
}

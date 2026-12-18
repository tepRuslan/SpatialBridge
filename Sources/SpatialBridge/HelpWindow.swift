import AppKit
import WebKit

@MainActor
final class HelpWindow: NSObject, WKNavigationDelegate {
    let window: NSWindow
    private let browser: WKWebView

    override init() {
        let content = WKWebpagePreferences()
        content.allowsContentJavaScript = false
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences = content
        configuration.websiteDataStore = .nonPersistent()
        browser = WKWebView(frame: .zero, configuration: configuration)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        browser.navigationDelegate = self
        window.title = "Инструкция Spatial Bridge"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.minSize = NSSize(width: 390, height: 320)
        window.contentView = browser
        window.center()
        if let url = Bundle.main.url(forResource: "Help.ru", withExtension: "html") {
            browser.loadFileURL(url, allowingReadAccessTo: url)
        }
    }

    nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url, url.scheme == "https" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
        }
    }
}

import AppKit
import Combine
import SwiftUI

@MainActor
final class BridgeAppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let model: RelayViewModel
    private let preferences: AppPreferences
    private var window: NSWindow?
    private var settingsWindow: NSWindow?
    private var help: HelpWindow?
    private var statusItem: NSStatusItem?
    private var subscription: AnyCancellable?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var monitoringActivity: NSObjectProtocol?
    private var lastStatusText: String?
    private var launchIsComplete = false
    private var isBackground: Bool { NSApp.activationPolicy() == .accessory }

    init(preferences: AppPreferences, model: RelayViewModel) {
        self.preferences = preferences
        self.model = model
        super.init()
    }

    convenience init(preferences: AppPreferences) {
        self.init(preferences: preferences, model: RelayViewModel())
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        buildMenus()
        makeStatusItem()
        monitoringActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Автоматическое обнаружение и перенаправление звука в фоне")
        subscription = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatus() }
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.stopForSleep() }
        })
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.resumeAfterWake() }
        })
        model.beginMonitoring()
        if preferences.launchPresentation == .window { showMainWindow(nil) }
        launchIsComplete = true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if settingsWindow?.isVisible == true { preferences.refreshLoginStatus() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let monitoringActivity { ProcessInfo.processInfo.endActivity(monitoringActivity) }
    }

    @objc func enterBackground() {
        guard NSApp.setActivationPolicy(.accessory) else { return }
        for win in [window, settingsWindow, help?.window].compactMap({ $0 }) { win.orderOut(nil) }
        NSApp.hide(nil)
    }

    @objc func showMainWindow(_ sender: Any?) {
        guard NSApp.activationPolicy() == .regular || NSApp.setActivationPolicy(.regular) else { return }
        if window == nil {
            let view = BridgeView(model: model, enterBackground: { [weak self] in self?.enterBackground() })
            let win = NSWindow(contentViewController: NSHostingController(rootView: view))
            win.title = "Spatial Bridge"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.setContentSize(NSSize(width: 540, height: 490))
            win.minSize = NSSize(width: 490, height: 420)
            win.isReleasedWhenClosed = false
            win.isRestorable = false
            win.center()
            window = win
        }
        if let window { present(window) }
    }

    @objc func showSettings(_ sender: Any?) {
        preferences.refreshLoginStatus()
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(preferences: preferences))
            controller.sizingOptions = [.preferredContentSize]
            let win = NSWindow(contentViewController: controller)
            win.styleMask = [.titled, .closable]
            win.title = "Настройки Spatial Bridge"
            win.isReleasedWhenClosed = false
            win.isRestorable = false
            win.center()
            settingsWindow = win
        }
        if let settingsWindow { present(settingsWindow) }
    }

    @objc func showHelp(_ sender: Any?) {
        if help == nil { help = HelpWindow() }
        if let help { present(help.window) }
    }

    private func present(_ window: NSWindow) {
        NSApp.unhideWithoutActivation()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if launchIsComplete { showMainWindow(nil) }
        return false
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { makeControlMenu() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !model.isReadyToTerminate else { return .terminateNow }
        model.prepareForTermination { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    private func item(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        return item
    }

    private func submenu(_ title: String, in root: NSMenu) -> NSMenu {
        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        header.submenu = menu
        root.addItem(header)
        return menu
    }

    private func buildMenus() {
        let root = NSMenu()
        let app = NSApplication.shared
        let application = submenu("Spatial Bridge", in: root)
        application.addItem(item("О программе Spatial Bridge", #selector(about)))
        application.addItem(.separator())
        application.addItem(item("Настройки…", #selector(showSettings(_:)), key: ","))
        application.addItem(.separator())
        let services = NSMenu(title: "Службы")
        let serviceItem = NSMenuItem(title: "Службы", action: nil, keyEquivalent: "")
        serviceItem.submenu = services
        application.addItem(serviceItem)
        app.servicesMenu = services
        application.addItem(.separator())
        application.addItem(item("Скрыть Spatial Bridge", #selector(NSApplication.hide(_:)), key: "h", target: app))
        let hideOthers = item("Скрыть остальные", #selector(NSApplication.hideOtherApplications(_:)), key: "h", target: app)
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        application.addItem(hideOthers)
        application.addItem(item("Показать все", #selector(NSApplication.unhideAllApplications(_:)), target: app))
        application.addItem(.separator())
        application.addItem(item("Завершить Spatial Bridge", #selector(quit), key: "q"))

        let file = submenu("File", in: root)
        file.addItem(item("Открыть окно", #selector(showMainWindow(_:)), key: "n"))
        file.addItem(NSMenuItem(title: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))

        let edit = submenu("Edit", in: root)
        for (name, selector, key) in [("Отменить", "undo:", "z"), ("Повторить", "redo:", "Z"),
                                      ("Вырезать", "cut:", "x"), ("Скопировать", "copy:", "c"),
                                      ("Вставить", "paste:", "v"), ("Выбрать всё", "selectAll:", "a")] {
            edit.addItem(NSMenuItem(title: name, action: NSSelectorFromString(selector), keyEquivalent: key))
        }
        let view = submenu("View", in: root)
        view.addItem(item("Работать в фоне", #selector(enterBackground), key: "b"))
        let fullscreen = NSMenuItem(title: "Полноэкранный режим", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullscreen.keyEquivalentModifierMask = [.command, .control]
        view.addItem(fullscreen)

        let windows = submenu("Window", in: root)
        windows.addItem(NSMenuItem(title: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windows.addItem(NSMenuItem(title: "Масштабировать", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        windows.addItem(item("Все окна на передний план", #selector(NSApplication.arrangeInFront(_:)), target: app))
        app.windowsMenu = windows
        let help = submenu("Help", in: root)
        help.addItem(item("Инструкция Spatial Bridge", #selector(showHelp(_:)), key: "?"))
        app.helpMenu = help
        app.mainMenu = root
    }

    private func makeControlMenu() -> NSMenu {
        let menu = NSMenu()
        let status = NSMenuItem(title: model.statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(item(isBackground ? "Вернуть окно и значок в Dock" : "Открыть Spatial Bridge", #selector(showMainWindow(_:))))
        if !isBackground { menu.addItem(item("Работать в фоне", #selector(enterBackground))) }
        menu.addItem(.separator())
        menu.addItem(item("Настройки…", #selector(showSettings(_:))))
        menu.addItem(item("Завершить Spatial Bridge", #selector(quit)))
        return menu
    }

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        guard let button = item.button else { return }
        button.setAccessibilityLabel("Spatial Bridge")
        button.setAccessibilityHelp("Нажатие переключает окно и фон. Правый клик открывает меню.")
        button.target = self
        button.action = #selector(statusButtonClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatus()
    }

    @objc private func statusButtonClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        switch StatusClickAction.resolve(event: event?.type, modifiers: event?.modifierFlags ?? []) {
        case .togglePresentation:
            if isBackground { showMainWindow(nil) } else { enterBackground() }
        case .openMenu:
            let edge = sender.isFlipped ? sender.bounds.maxY + 1 : sender.bounds.minY - 1
            sender.highlight(true)
            defer { sender.highlight(false) }
            makeControlMenu().popUp(positioning: nil, at: NSPoint(x: sender.bounds.minX, y: edge), in: sender)
        }
    }

    private func updateStatus() {
        guard lastStatusText != model.menuBarStatusText else { return }
        lastStatusText = model.menuBarStatusText
        let button = statusItem?.button
        button?.image = NSImage(systemSymbolName: model.menuBarSymbolName, accessibilityDescription: "Spatial Bridge")
        button?.image?.isTemplate = true
        button?.toolTip = model.menuBarStatusText
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(enterBackground) || !isBackground
    }

    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(
            string: "Пространственное стерео для AirPods.\nАудиодвижок Spatial Relay · shevlfs · MIT")])
    }
}

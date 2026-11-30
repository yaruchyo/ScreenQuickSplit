import AppKit
import SwiftUI
import ScreenQuickSplitProtocol

@MainActor
final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store: SessionStore
    private let instanceLock: InstanceLock
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private let presentationSwitch = NSSwitch()
    private let statusLabel = NSTextField(labelWithString: "Starting…")
    private let progress = NSProgressIndicator()
    private var releaseItem: NSMenuItem?
    private var permissionItem: NSMenuItem?
    private var recheckItem: NSMenuItem?
    private var presentationCommand: NSMenuItem?
    private var terminationPending = false
    private var cleanupComplete = false

    init(store: SessionStore, instanceLock: InstanceLock) {
        self.store = store; self.instanceLock = instanceLock
        super.init()
        store.onSemanticChange = { [weak self] in self?.renderMenu($0) }
        store.onQuitReady = { [weak self] in
            guard let self else { return }
            self.cleanupComplete = true
            if self.terminationPending { NSApp.reply(toApplicationShouldTerminate: true) }
            else { NSApp.terminate(nil) }
        }
        store.onQuitCancelled = { [weak self] in
            guard let self else { return }
            if self.terminationPending {
                self.terminationPending = false
                NSApp.reply(toApplicationShouldTerminate: false)
            }
            self.showMainWindow()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installMainMenu()
        installStatusItem()
        showMainWindow()
        store.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow(); return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if cleanupComplete { return .terminateNow }
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        DispatchQueue.main.async { [weak self] in self?.store.requestQuit() }
        return .terminateLater
    }

    private func installMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: ProductIdentity.name)
        let about = appMenu.addItem(withTitle: "About \(ProductIdentity.name)", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        appMenu.addItem(.separator())
        let settings = appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        let presentation = appMenu.addItem(withTitle: "Enable Presentation mode",
            action: #selector(togglePresentationCommand), keyEquivalent: "p")
        presentation.keyEquivalentModifierMask = [.command, .option]
        presentation.target = self
        presentationCommand = presentation
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(ProductIdentity.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit \(ProductIdentity.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; menu.addItem(appItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        let show = windowMenu.addItem(withTitle: "Show \(ProductIdentity.name)", action: #selector(showMainWindow), keyEquivalent: "0")
        show.target = self
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu; menu.addItem(windowItem)
        NSApp.mainMenu = menu; NSApp.windowsMenu = windowMenu
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: ProductIdentity.name)
        item.button?.toolTip = ProductIdentity.name
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 302, height: 68))
        let title = NSTextField(labelWithString: "Presentation mode")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 16, y: 38, width: 200, height: 18)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = NSRect(x: 16, y: 16, width: 224, height: 16)
        statusLabel.lineBreakMode = .byTruncatingTail
        presentationSwitch.frame = NSRect(x: 248, y: 31, width: 42, height: 26)
        presentationSwitch.target = self; presentationSwitch.action = #selector(togglePresentation)
        presentationSwitch.setAccessibilityLabel("Presentation mode")
        presentationSwitch.identifier = NSUserInterfaceItemIdentifier("menu-presentation-toggle")
        progress.style = .spinning; progress.controlSize = .small
        progress.frame = NSRect(x: 260, y: 10, width: 16, height: 16)
        progress.isDisplayedWhenStopped = false
        [title, statusLabel, presentationSwitch, progress].forEach(row.addSubview)
        let control = NSMenuItem(); control.view = row; menu.addItem(control)
        menu.addItem(.separator())
        addMenuItem("Show \(ProductIdentity.name)", action: #selector(showMainWindow), menu: menu)
        addMenuItem("Settings…", action: #selector(showSettings), menu: menu)
        menu.addItem(.separator())
        permissionItem = addMenuItem("Grant permissions", action: #selector(grantPermissions), menu: menu)
        recheckItem = addMenuItem("Refresh", action: #selector(recheck), menu: menu)
        releaseItem = addMenuItem("Release native session", action: #selector(releaseSession), menu: menu)
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit \(ProductIdentity.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        item.menu = menu; statusItem = item
        renderMenu(store.state)
    }

    @discardableResult private func addMenuItem(_ title: String, action: Selector, menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self; return item
    }

    func menuWillOpen(_ menu: NSMenu) { renderMenu(store.state); store.poll() }

    private func renderMenu(_ state: SessionViewState) {
        presentationSwitch.state = state.presentationEnabled ? .on : .off
        presentationSwitch.isEnabled = state.canToggle
        presentationCommand?.title = state.presentationEnabled ? "Disable Presentation mode" : "Enable Presentation mode"
        presentationCommand?.isEnabled = state.canToggle
        presentationSwitch.setAccessibilityValue(state.presentationEnabled ? "On" : "Off")
        presentationSwitch.toolTip = state.message
        statusLabel.stringValue = state.headline
        if state.busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        releaseItem?.isEnabled = state.canRelease
        permissionItem?.isEnabled = state.canGrantPermissions
        permissionItem?.isHidden = state.permissionsGranted
        recheckItem?.isEnabled = state.canRecheck
        recheckItem?.title = state.permissionsGranted || state.resourcesRetained ? "Refresh" : "Restart / recheck"
        statusItem?.button?.toolTip = "\(ProductIdentity.name) — \(state.headline)"
    }

    @objc private func togglePresentation() {
        store.setPresentationEnabled(presentationSwitch.state == .on)
        renderMenu(store.state) // Always return to observed state until verified.
    }
    @objc private func togglePresentationCommand() {
        store.setPresentationEnabled(!store.state.presentationEnabled)
    }
    @objc private func grantPermissions() { store.grantPermissions() }
    @objc private func recheck() { store.refresh() }
    @objc private func releaseSession() { store.release() }

    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: ProductIdentity.name])
    }

    @objc func showMainWindow() {
        if mainWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 620),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = ProductIdentity.name; window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MainView(store: store))
            window.center(); window.setFrameAutosaveName("ScreenQuickSplitMain")
            mainWindow = window
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 440),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "\(ProductIdentity.name) Settings"; window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(store: store))
            window.center(); settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

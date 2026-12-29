import AppKit
import Combine
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let controller = DictationController()
    private let hud = FloatingHUDController()
    private lazy var settingsWindow = SettingsWindowController(controller: controller)
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var subscriptions = Set<AnyCancellable>()
    private var hotkeyWatcher: Any?
    /// Dictated text belongs to the app the user came from, so remember it across our own windows.
    private var previousApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        controller.hudPresenter = hud
        setUpStatusItem()
        popover.behavior = .transient
        popover.delegate = self
        settingsWindow.onClose = { [weak self] in self?.returnFocus() }
        trackFrontmostApp()
        // Pressing the dictation key with the popover open means "type where I was".
        hotkeyWatcher = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, self.popover.isShown, event.keyCode == self.controller.settings.hotkey.keyCode { self.closePopover() }
            }
            return event
        }
        controller.start()
        welcomeIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) { controller.stop() }

    /// Opening the app again from Finder or Spotlight has no Dock icon to land on; show Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    private func welcomeIfNeeded() {
        let key = "didShowPermissions"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if !controller.isMicGranted || !controller.isAccessibilityGranted { settingsWindow.show(.general) }
    }

    // MARK: Status item

    private enum Icon: Equatable { case idle, listening, transcribing }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        controller.$state
            .map { state -> Icon in
                switch state {
                case .listening: .listening
                case .transcribing: .transcribing
                default: .idle
                }
            }
            .removeDuplicates()
            .sink { [weak self] in self?.setIcon($0) }
            .store(in: &subscriptions)
    }

    private func setIcon(_ icon: Icon) {
        let image: NSImage?, label: String
        switch icon {
        case .idle:
            label = "TinyDictate"
            image = Self.mark
        case .listening:
            label = "TinyDictate, listening"
            image = Self.badge("waveform.circle.fill", .systemRed)
        case .transcribing:
            label = "TinyDictate, transcribing"
            image = Self.badge("ellipsis.circle.fill", .systemOrange)
        }
        image?.accessibilityDescription = label
        statusItem.button?.image = image
        statusItem.button?.toolTip = label
    }

    private static func badge(_ symbol: String, _ color: NSColor) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular).applying(.init(paletteColors: [.white, color]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    /// The app's mark as a menu bar template.
    private static let mark: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            NSColor.black.setFill()
            for bar in Mark.bars {
                NSBezierPath(roundedRect: NSRect(x: rect.midX + bar.x - bar.width / 2, y: rect.midY - bar.height / 2,
                                                 width: bar.width, height: bar.height),
                             xRadius: bar.width / 2, yRadius: bar.width / 2).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showContextMenu()
        } else if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let dictate = menu.addItem(withTitle: controller.isListening ? "Stop Dictating" : "Start Dictating",
                                   action: #selector(toggleDictation), keyEquivalent: "")
        dictate.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit TinyDictate", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        // Attaching the menu only for this click keeps left click free for the popover.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: Popover

    private func openPopover() {
        guard let button = statusItem.button else { return }
        let actions = PopoverActions(
            toggleDictation: { [weak self] in self?.toggleDictation() },
            openSettings: { [weak self] tab in self?.showSettings(tab) },
            quit: { NSApp.terminate(nil) })
        let host = NSHostingController(rootView: MenuBarPopoverView(controller: controller, actions: actions))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func closePopover() {
        popover.performClose(nil)
        returnFocus()
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        returnFocus()
    }

    private func showSettings(_ tab: SettingsTab?) {
        // Show the window first so that closing the popover does not hand focus away.
        settingsWindow.show(tab)
        popover.performClose(nil)
    }

    @objc private func openSettings() { showSettings(nil) }

    // MARK: Dictation and focus

    @objc private func toggleDictation() {
        if popover.isShown { closePopover() }
        Task { [weak self] in
            // Core pastes into whichever app is frontmost, so wait for focus to land there.
            for _ in 0..<20 where NSApp.isActive && self?.settingsWindow.window == nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
            self?.controller.toggleDictation()
        }
    }

    private func trackFrontmostApp() {
        let own = ProcessInfo.processInfo.processIdentifier
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != own { previousApp = app }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
            .filter { $0.processIdentifier != own }
            .sink { [weak self] in self?.previousApp = $0 }
            .store(in: &subscriptions)
    }

    private func returnFocus() {
        guard NSApp.isActive, settingsWindow.window == nil, let app = previousApp, !app.isTerminated else { return }
        if #available(macOS 14.0, *) { NSApp.yieldActivation(to: app) }
        app.activate(options: [])
    }

    // MARK: Main menu

    /// An accessory app never shows this menu, but it is what makes ⌘, ⌘Q ⌘W and the
    /// editing shortcuts reach the settings window and its text fields.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        let appMenu = submenu("TinyDictate")
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit TinyDictate", action: #selector(NSApplication.terminate), keyEquivalent: "q")

        let edit = submenu("Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")

        let window = submenu("Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")
        return main
    }
}

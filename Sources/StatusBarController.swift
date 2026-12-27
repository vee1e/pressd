import AppKit
import ApplicationServices
import Foundation

final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let configManager: ConfigManager
    private let eventTapManager: EventTapManager

    private let statusHeaderItem = NSMenuItem(title: "pressd — Starting…", action: nil, keyEquivalent: "")
    private let enableItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
    private let debugItem = NSMenuItem(title: "Debug Logging", action: #selector(toggleDebugLogging), keyEquivalent: "")
    private let reloadItem = NSMenuItem(title: "Reload Config", action: #selector(reloadConfig), keyEquivalent: "r")
    private let accessibilityItem = NSMenuItem(
        title: "Grant Accessibility Permission…",
        action: #selector(requestAccessibility),
        keyEquivalent: ""
    )
    private let quitItem = NSMenuItem(title: "Quit pressd", action: #selector(quitApp), keyEquivalent: "q")

    init(configManager: ConfigManager, eventTapManager: EventTapManager) {
        self.configManager = configManager
        self.eventTapManager = eventTapManager
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        setupMenu()
        refreshUI()
    }

    private func setupMenu() {
        let menu = NSMenu()

        statusHeaderItem.isEnabled = false
        menu.addItem(statusHeaderItem)
        menu.addItem(.separator())

        enableItem.target = self
        menu.addItem(enableItem)

        debugItem.target = self
        menu.addItem(debugItem)

        reloadItem.target = self
        menu.addItem(reloadItem)

        accessibilityItem.target = self
        menu.addItem(accessibilityItem)

        menu.addItem(.separator())

        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    func refreshUI() {
        let cfg = configManager.current
        let tapMode = eventTapManager.mode

        enableItem.state = cfg.enabled ? .on : .off
        debugItem.state = cfg.debug ? .on : .off
        statusItem.isVisible = cfg.showMenuBar

        let needsAccessibility = (tapMode != .active) && !AXIsProcessTrusted()
        accessibilityItem.isHidden = !needsAccessibility

        if !cfg.enabled {
            statusHeaderItem.title = "pressd — Paused"
        } else {
            statusHeaderItem.title = "pressd — \(tapMode.statusLabel)"
        }

        if let button = statusItem.button {
            let symbolName = cfg.enabled
                ? "dot.circle.and.hand.point.up.left.fill"
                : "hand.point.up.left"
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "pressd") {
                img.isTemplate = true
                button.image = img
                button.title = ""
            } else {
                button.image = nil
                button.title = "pressd"
            }
            button.appearsDisabled = !cfg.enabled || (tapMode != .active)
            button.toolTip = statusHeaderItem.title
        }
    }

    @objc private func toggleEnabled() {
        configManager.updateAndPersist({ cfg in
            cfg.enabled.toggle()
        }, reason: "menu_toggle_enabled")
    }

    @objc private func toggleDebugLogging() {
        configManager.updateAndPersist({ cfg in
            cfg.debug.toggle()
        }, reason: "menu_toggle_debug")
    }

    @objc private func reloadConfig() {
        configManager.reload(reason: "menu_reload")
    }

    @objc private func requestAccessibility() {
        eventTapManager.requestAccessibilityPrompt()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshUI()
    }

    @objc private func quitApp() {
        Logger.shared.info("quit requested from menu bar")
        NSApplication.shared.terminate(nil)
    }
}

import AppKit
import CloudLogins
import Observation
import PanelKit
import SystemHealth

/// The menu bar item: the app's mark as a template image, or a yellow/red attention symbol while any
/// monitor has a message, updated whenever the label changes. A click toggles the panel; a right
/// click or Control-click opens the status item's menu.
@MainActor
final class StatusItemController: NSObject {
    /// The menu bar font's 13 pt draws symbols smaller than many menu bar icons.
    private static let symbolPointSize: CGFloat = 16

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let cloudLogins: CloudLoginsMonitor
    private let keepAwake: KeepAwakeMonitor
    private let updater: Updater
    private let togglePanel: () -> Void
    private let openSettings: () -> Void
    /// The open right-click menu's items, indexed by each `NSMenuItem.tag`.
    private var menuItems: [RightClickMenuItem] = []
    /// Actionable due login IDs snapshotted when the right-click menu opens.
    private var menuDueIDs: [UUID] = []
    private var shownLabel: MenuBarLabel?

    var button: NSStatusBarButton? { statusItem.button }

    /// Puts the item back in the menu bar if it isn't shown there.
    func makeVisible() {
        statusItem.isVisible = true
    }

    init(
        monitor: HealthMonitor,
        cloudLogins: CloudLoginsMonitor,
        keepAwake: KeepAwakeMonitor,
        aiUsage: AIUsageMonitor,
        agents: AgentWatcherMonitor,
        pullRequests: PullRequestsMonitor,
        updater: Updater,
        togglePanel: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) {
        self.cloudLogins = cloudLogins
        self.keepAwake = keepAwake
        self.updater = updater
        self.togglePanel = togglePanel
        self.openSettings = openSettings
        super.init()
        statusItem.behavior = .terminationOnRemoval
        // Shown at every launch, so opening the app again after its item was removed brings it back.
        statusItem.isVisible = true
        statusItem.button?.target = self
        statusItem.button?.action = #selector(buttonClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem.button?.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: Self.symbolPointSize, weight: .regular)
        Task { [weak self] in
            let labels = Observations {
                menuBarLabel(
                    messages: panelMessages(
                        monitor, cloudLogins: cloudLogins, keepAwake: keepAwake, aiUsage: aiUsage, agents: agents,
                        pullRequests: pullRequests,
                        locale: .current))
            }
            for await label in labels {
                self?.show(label)
            }
        }
    }

    @objc private func buttonClicked() {
        // A Control-click arrives as a left mouse-up with Control held.
        let event = NSApp.currentEvent
        let isSecondaryClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isSecondaryClick {
            showMenu()
        } else {
            togglePanel()
        }
    }

    /// Opens the right-click menu, built for the state at this moment.
    private func showMenu() {
        statusItem.menu = makeMenu()
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func makeMenu() -> NSMenu {
        menuDueIDs = cloudLogins.coordinator.actionableDueLoginIDs
        menuItems = rightClickMenu(
            actionableDueCount: menuDueIDs.count,
            updateVersion: updater.updateVersion,
            isRelaunchPostponed: updater.isRelaunchPostponed)
        let menu = NSMenu()
        let keepAwakeItem = NSMenuItem(
            title: keepAwake.isOn ? "Turn Keep Awake Off" : "Turn Keep Awake On",
            action: #selector(toggleKeepAwakeChosen),
            keyEquivalent: "")
        keepAwakeItem.target = self
        menu.addItem(keepAwakeItem)
        menu.addItem(.separator())
        for (index, item) in menuItems.enumerated() {
            if item == .separator {
                menu.addItem(.separator())
                continue
            }
            let menuItem = NSMenuItem(
                title: item.title, action: #selector(menuItemChosen), keyEquivalent: item.keyEquivalent)
            menuItem.target = self
            menuItem.tag = index
            menu.addItem(menuItem)
        }
        return menu
    }

    @objc private func toggleKeepAwakeChosen() {
        keepAwake.toggle()
    }

    @objc private func menuItemChosen(_ sender: NSMenuItem) {
        guard menuItems.indices.contains(sender.tag) else { return }
        switch menuItems[sender.tag] {
        case .logInToDue: cloudLogins.coordinator.logIn(menuDueIDs)
        case .installUpdate, .checkForUpdates: updater.checkForUpdates()
        case .settings: openSettings()
        case .quit: NSApp.terminate(nil)
        case .separator: break
        }
    }

    /// `Observations` yields after every reading, most often with the label unchanged.
    private func show(_ label: MenuBarLabel) {
        guard label != shownLabel, let button = statusItem.button else { return }
        shownLabel = label
        button.image = Self.image(for: label)
        button.setAccessibilityLabel(label.accessibilityLabel)
    }

    /// The app's mark is a template, which the menu bar tints; the attention symbol is drawn in
    /// yellow (warnings only) or red (any red message), so it isn't a template. A palette colours
    /// each layer in turn so the exclamation mark stays legible against its triangle.
    private static func image(for label: MenuBarLabel) -> NSImage? {
        guard let symbolName = label.symbolName, let attention = label.attention else {
            return NSImage(resource: .menuBarIcon)
        }
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        let colors: [NSColor] = switch attention {
        case .yellow: [.black, .systemYellow]
        case .red: [.white, .systemRed]
        }
        let image = symbol?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: colors))
        image?.isTemplate = false
        return image
    }
}

extension StatusItemController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(menuItemChosen),
              menuItems.indices.contains(menuItem.tag)
        else { return true }
        switch menuItems[menuItem.tag] {
        case .installUpdate, .checkForUpdates:
            return updater.canCheckForUpdates
        case .logInToDue, .settings, .quit, .separator:
            return true
        }
    }
}

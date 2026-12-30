// The optional menu bar icon: shows what is on, and turns everything black.

import AppKit

final class MenuBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let options: Watcher.Options
    private let blackout: BlackoutController?

    init(options: Watcher.Options, blackout: BlackoutController?) {
        self.options = options
        self.blackout = blackout
        super.init()
        item.button?.image = NSImage(systemSymbolName: "eyes", accessibilityDescription: "Mac24x7")
        item.button?.toolTip = "Mac24x7"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = options.blankWhenClosed ? "Keeps running with the lid closed" : "Sleeps when the lid closes"
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "").isEnabled = false
        if blackout != nil {
            menu.addItem(.separator())
            // Shown for reference: the shortcut itself works everywhere.
            add("Turn Everything Black", #selector(goDark), key: "b", to: menu)
                .keyEquivalentModifierMask = [.control, .option, .command]
        }
        if Self.app != nil {
            menu.addItem(.separator())
            add("Mac24x7 Settings…", #selector(openApp), to: menu)
        }
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, key: String = "", to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func goDark() {
        blackout?.start()
    }

    @objc private func openApp() {
        guard let app = Self.app else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Mac24x7.app, when this runs as the helper inside it.
    private static let app: URL? = {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : nil
    }()
}

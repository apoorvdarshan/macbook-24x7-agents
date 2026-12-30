// The optional menu bar icon, to turn the options on and off.

import AppKit

final class MenuBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let settings: Settings
    private var isBusy = false

    init(settings: Settings) {
        self.settings = settings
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
        // Without the app, options are changed in Terminal.
        guard Self.app != nil else {
            menu.addItem(withTitle: "Change options with mac24x7 on", action: nil, keyEquivalent: "").isEnabled = false
            return
        }
        addSwitch("Keep Running with the Lid Closed", \.isOn, to: menu)
        addSwitch("Turn Displays Off Again", \.keepDisplaysOff, to: menu)
        addSwitch("Mute While Closed", \.mute, to: menu)
        menu.addItem(.separator())
        add("Mac24x7 Settings…", #selector(openApp), to: menu)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func addSwitch(_ title: String, _ option: WritableKeyPath<Settings, Bool>, to menu: NSMenu) {
        let item = add(title, #selector(change), to: menu)
        item.state = settings[keyPath: option] ? .on : .off
        item.isEnabled = !isBusy
        item.representedObject = option
    }

    /// Installs the new options, which replaces this program. Turning it off
    /// removes the icon too; the app turns it on again.
    @objc private func change(_ item: NSMenuItem) {
        guard let app = Self.app, let option = item.representedObject as? WritableKeyPath<Settings, Bool> else { return }
        var new = settings
        new[keyPath: option].toggle()
        isBusy = true
        Command(resources: app.appendingPathComponent("Contents/Resources")).apply(new) { outcome in
            self.isBusy = false
            guard case .failed(let reason) = outcome else { return }
            let alert = NSAlert()
            alert.messageText = "That didn't work"
            alert.informativeText = reason
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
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

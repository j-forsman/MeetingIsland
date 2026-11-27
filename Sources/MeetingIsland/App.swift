import AppKit
import Combine
import SwiftUI

@main
@MainActor
enum MeetingIslandMain {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render") {
            RenderPreview.run(dir: i + 1 < args.count ? args[i + 1] : NSTemporaryDirectory())
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate   // weak; `delegate` lives as long as run() does
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store = MeetingStore()
    private var island: IslandWindowController?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var iconObserver: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.mainMenu()
        island = IslandWindowController(store: store)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "calendar.badge.clock", accessibilityDescription: "MeetingIsland")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        iconObserver = store.$showMenuBarIcon.sink { [weak self] show in
            MainActor.assumeIsolated { self?.statusItem?.isVisible = show }
        }

        store.start()
        if CommandLine.arguments.contains("--demo") { store.startDemo() }
    }

    /// Opening the app again (Finder, Spotlight, `open`) shows Settings: the
    /// way back in when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = store.problem
            ?? store.nextMeeting.map { "Nästa: \($0.title), \(Format.when($0.start))" }
            ?? "Inga möten de närmaste 12 timmarna"
        menu.addItem(NSMenuItem(title: status.count > 80 ? String(status.prefix(79)) + "…" : status, action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(item("Visa testnedräkning", #selector(startDemo)))
        menu.addItem(item("Inställningar…", #selector(showSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Avsluta MeetingIsland", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func startDemo() {
        store.startDemo()
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView().environmentObject(store)))
            window.title = "MeetingIsland"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// An accessory app shows no menu bar, but key equivalents still go through
    /// the main menu: without an Edit menu, ⌘V wouldn't paste the client ID.
    private static func mainMenu() -> NSMenu {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Stäng fönster", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = NSMenu(title: "Redigera")
        edit.addItem(withTitle: "Klipp ut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopiera", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Klistra in", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Markera allt", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let main = NSMenu()
        for submenu in [appMenu, edit] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        return main
    }
}

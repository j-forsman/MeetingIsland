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
    private var iconObservers: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.mainMenu()
        island = IslandWindowController(store: store)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        store.$showMenuBarIcon
            .sink { [weak self] show in MainActor.assumeIsolated { self?.statusItem?.isVisible = show } }
            .store(in: &iconObservers)
        // Without meetings to read there are no countdowns either, and nothing
        // else would show it: say so in the menu bar.
        store.$problem
            .removeDuplicates()
            .sink { [weak self] problem in
                MainActor.assumeIsolated {
                    let button = self?.statusItem?.button
                    button?.image = Self.menuBarIcon(problem: problem)
                    button?.toolTip = problem
                }
            }
            .store(in: &iconObservers)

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
        let ahead = store.meetingsAhead
        if let problem = store.problem {
            menu.addItem(NSMenuItem(title: Format.shortened(problem, to: 80), action: nil, keyEquivalent: ""))
        } else if ahead.isEmpty {
            menu.addItem(NSMenuItem(title: L("Inga möten de närmaste 12 timmarna", "No meetings in the next 12 hours"), action: nil, keyEquivalent: ""))
        }
        if !ahead.isEmpty {
            let canJoin = ahead.contains { $0.joinURL != nil }
            menu.addItem(.sectionHeader(title: canJoin ? L("Möten – klicka för att ansluta", "Meetings – click to join") : L("Möten", "Meetings")))
            ahead.forEach { menu.addItem(meetingItem($0, now: Date())) }
        }
        menu.addItem(.separator())
        menu.addItem(item(L("Visa testnedräkning", "Show Test Countdown"), #selector(startDemo)))
        menu.addItem(item(L("Inställningar…", "Settings…"), #selector(showSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("Avsluta MeetingIsland", "Quit MeetingIsland"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// A meeting's row: a click joins it. Without a link it is only information.
    func meetingItem(_ meeting: Meeting, now: Date) -> NSMenuItem {
        let title = Format.menuTitle(meeting, now: now)
        guard meeting.joinURL != nil else { return NSMenuItem(title: title, action: nil, keyEquivalent: "") }
        let item = item(title, #selector(joinMeeting))
        item.image = NSImage(systemSymbolName: "video", accessibilityDescription: L("Anslut", "Join"))
        item.representedObject = meeting
        return item
    }

    static func menuBarIcon(problem: String?) -> NSImage? {
        problem == nil
            ? NSImage(systemSymbolName: "calendar.badge.clock", accessibilityDescription: "MeetingIsland")
            : NSImage(systemSymbolName: "calendar.badge.exclamationmark", accessibilityDescription: L("MeetingIsland: kan inte läsa kalendern", "MeetingIsland: can't read the calendar"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func joinMeeting(_ sender: NSMenuItem) {
        if let meeting = sender.representedObject as? Meeting { store.join(meeting) }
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
    /// Nobody sees these titles, so they aren't translated.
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

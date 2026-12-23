import AppKit
import SwiftUI

/// `--render <dir>`: draws the island in each state, plus Settings, to PNGs so
/// the UI can be checked without screen-recording permission (as in AgentIsland).
/// `-language en` (or sv) picks the language: UserDefaults reads it from there.
@MainActor
enum RenderPreview {
    static func run(dir: String) {
        _ = NSApplication.shared
        let start = Date().addingTimeInterval(3600)
        let meeting = Meeting(
            id: "preview", title: "Sprint-planering med hela teamet", start: start,
            end: start.addingTimeInterval(1800), location: "Rum Göteborg",
            joinURL: URL(string: "https://teams.microsoft.com/l/meetup-join/preview")
        )
        let states: [(name: String, secondsLeft: TimeInterval, expanded: Bool, chaos: Bool)] = [
            ("island_collapsed", 42, false, false),
            ("island_collapsed_soon", 25, false, false),
            ("island_collapsed_urgent", 12, false, false),
            ("island_collapsed_alarm", 3, false, false),
            ("island_collapsed_now", -20, false, false),
            ("island_expanded", 42, true, false),
            ("island_chaos", 3, true, true)
        ]
        for state in states {
            drawIsland(IslandView(
                meeting: meeting, now: start.addingTimeInterval(-state.secondsLeft), lead: 60,
                expanded: state.expanded, chaos: state.chaos
            ), state.name, dir)
        }
        // The join button in the other services' colors (Teams is above).
        for (name, link) in [
            ("zoom", "https://zoom.us/j/1"), ("webex", "https://contoso.webex.com/meet/anna"),
            ("meet", "https://meet.google.com/abc-defg-hij"), ("other", "https://whereby.com/anna")
        ] {
            let online = Meeting(id: name, title: meeting.title, start: start, end: meeting.end, location: nil, joinURL: URL(string: link))
            drawIsland(IslandView(meeting: online, now: start.addingTimeInterval(-42), lead: 60, expanded: true), "island_join_\(name)", dir)
        }
        // A clash, with the widest countdown there is.
        let clash = Meeting(id: "clash", title: "Budgetgenomgång med ekonomi", start: start, end: meeting.end, location: nil, joinURL: nil)
        for expanded in [false, true] {
            drawIsland(
                IslandView(meeting: meeting, now: start.addingTimeInterval(-900), lead: 900, expanded: expanded, clashes: [clash]),
                expanded ? "island_clash_expanded" : "island_clash_collapsed", dir
            )
        }

        drawWindow(SettingsView().environmentObject(MeetingStore()), "settings", dir)
        // On its own: Settings shows it only with calendar access.
        let calendars = [
            CalendarInfo(id: "1", title: "Kalender", account: "Exchange"),
            CalendarInfo(id: "2", title: "Anna Andersson", account: "Exchange"),
            CalendarInfo(id: "3", title: "Privat", account: "iCloud")
        ]
        drawWindow(
            Form { CalendarPicker(calendars: calendars, hidden: .constant(["2"]), isExpanded: true) }
                .formStyle(.grouped).frame(width: 500, height: 260),
            "settings_calendars", dir
        )
    }

    private static func drawIsland(_ island: IslandView, _ name: String, _ dir: String) {
        let view = island
            .islandSurface(expanded: island.expanded)
            .padding(24)
            .background(Color(red: 0.15, green: 0.45, blue: 0.80))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        write(renderer.nsImage?.tiffRepresentation, "\(name).png", dir)
    }

    /// Form is scroll-backed, which ImageRenderer draws blank: use a real window.
    private static func drawWindow(_ content: some View, _ name: String, _ dir: String) {
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 500, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: content)
        window.orderFrontRegardless()
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            write(rep.tiffRepresentation, "\(name).png", dir)
        }
    }

    private static func write(_ tiff: Data?, _ name: String, _ dir: String) {
        guard let tiff, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            print("render failed: \(name)")
            return
        }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        do {
            try png.write(to: url)
            print("wrote \(url.path)")
        } catch {
            print("render failed: \(name): \(error.localizedDescription)")
        }
    }
}

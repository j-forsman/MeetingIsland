import AppKit
import SwiftUI

/// `--render <dir>`: draws the island in each state, plus Settings, to PNGs so
/// the UI can be checked without screen-recording permission (as in AgentIsland).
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
            let view = IslandView(
                meeting: meeting, now: start.addingTimeInterval(-state.secondsLeft), lead: 60,
                expanded: state.expanded, chaos: state.chaos
            )
                .islandSurface(expanded: state.expanded)
                .padding(24)
                .background(Color(red: 0.15, green: 0.45, blue: 0.80))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            write(renderer.nsImage?.tiffRepresentation, "\(state.name).png", dir)
        }

        // Form is scroll-backed, which ImageRenderer draws blank: use a real window.
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 500, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: SettingsView().environmentObject(MeetingStore()))
        window.orderFrontRegardless()
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            write(rep.tiffRepresentation, "settings.png", dir)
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

import AppKit
import Combine
import SwiftUI

// MARK: - Notch geometry (from AgentIsland)

extension NSScreen {
    /// Size of the physical notch, or `.zero` on displays without one.
    var notchSize: CGSize {
        guard safeAreaInsets.top > 0,
              let left = auxiliaryTopLeftArea?.width,
              let right = auxiliaryTopRightArea?.width, left > 0, right > 0
        else { return .zero }
        return CGSize(width: frame.width - left - right, height: safeAreaInsets.top)
    }

    /// The built-in (notched) display when present, else the menu bar screen.
    /// (Not `.main`: that follows this app's key window, e.g. Settings.)
    static var island: NSScreen? {
        screens.first { $0.notchSize.width > 0 } ?? screens.first
    }

    /// The notch, or AgentIsland's small centre gap on a display without one.
    var islandNotchSize: CGSize {
        let notch = notchSize
        if notch.width > 0 { return notch }
        return CGSize(width: 76, height: max(34, frame.maxY - visibleFrame.maxY))
    }

    /// Left edge of the notch (or of the centre gap) in global screen coordinates.
    var notchMinX: CGFloat {
        if notchSize.width > 0, let left = auxiliaryTopLeftArea?.width { return frame.minX + left }
        return frame.midX - islandNotchSize.width / 2
    }
}

/// The mirror image of AgentIsland's one-sided (Claude-only) island, which ends
/// at the notch's right edge: this one starts at the notch's left edge and
/// carries its content right of the notch. Side by side they read as one island.
enum IslandMetrics {
    /// Content right of the notch; AgentIsland's left side is 96 + 14.
    static let side: CGFloat = 110
    /// Gap between the notch and the ring; AgentIsland's readout keeps the same
    /// gap on the other side.
    static let badgeInset: CGFloat = 6
    // NotchShape insets its side walls by the top radius, so the frame is
    // widened by it on each side to keep the walls on the notch's edges.
    static let compactTopRadius: CGFloat = 8
    static let expandedTopRadius: CGFloat = 14
    static let detailsHeight: CGFloat = 108

    static var notch: CGSize { NSScreen.island?.islandNotchSize ?? CGSize(width: 200, height: 32) }

    static var compact: CGSize {
        CGSize(width: compactTopRadius + notch.width + side, height: notch.height)
    }

    /// Same walls as compact: the bigger top radius would otherwise eat 6pt of each side.
    static var expanded: CGSize {
        CGSize(width: compact.width - 2 * compactTopRadius + 2 * expandedTopRadius, height: notch.height + detailsHeight)
    }
}

/// Flat top flush with the screen edge, concave fillets on the top shoulders so
/// it melts into the menu bar, rounded bottom corners. From AgentIsland.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let maxR = min(rect.width, rect.height) / 2
        let tr = min(topRadius, maxR)
        let br = min(bottomRadius, maxR)
        let leftWall = rect.minX + tr
        let rightWall = rect.maxX - tr

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: leftWall, y: rect.minY + tr), control: CGPoint(x: leftWall, y: rect.minY))
        p.addLine(to: CGPoint(x: leftWall, y: rect.maxY - br))
        p.addQuadCurve(to: CGPoint(x: leftWall + br, y: rect.maxY), control: CGPoint(x: leftWall, y: rect.maxY))
        p.addLine(to: CGPoint(x: rightWall - br, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rightWall, y: rect.maxY - br), control: CGPoint(x: rightWall, y: rect.maxY))
        p.addLine(to: CGPoint(x: rightWall, y: rect.minY + tr))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rightWall, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

enum Theme {
    static let accent = Color(red: 0.40, green: 0.65, blue: 1.0)
    static let soon = Color(red: 0.98, green: 0.66, blue: 0.30)   // AgentIsland's Severity.warn
    static let live = Color(red: 0.96, green: 0.35, blue: 0.35)   // AgentIsland's Severity.critical

    static func tint(secondsLeft: TimeInterval) -> Color {
        secondsLeft <= 0 ? live : secondsLeft <= 10 ? soon : accent
    }
}

extension View {
    /// The black surface both the live island and RenderPreview draw on.
    func islandSurface(expanded: Bool, width: CGFloat? = nil) -> some View {
        let size = expanded ? IslandMetrics.expanded : IslandMetrics.compact
        let shape = NotchShape(
            topRadius: expanded ? IslandMetrics.expandedTopRadius : IslandMetrics.compactTopRadius,
            bottomRadius: expanded ? 24 : 13
        )
        let edge = LinearGradient(colors: [.white.opacity(0.20), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom)
        return frame(width: width ?? size.width, height: size.height, alignment: .topLeading)
            .background(shape.fill(Color.black))
            // Edge only below the notch band, and only when expanded: the left
            // shoulder lies on top of AgentIsland's island, and a stroke there
            // would draw a faint arc on it.
            .overlay(
                shape.stroke(edge, lineWidth: 1)
                    .opacity(expanded ? 1 : 0)
                    .mask(alignment: .top) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: IslandMetrics.notch.height)
                            Color.black
                        }
                    }
            )
            .clipShape(shape)
            .foregroundStyle(.white)
    }
}

// MARK: - Views

struct IslandRootView: View {
    @EnvironmentObject private var store: MeetingStore
    /// False while hidden, true right after showing, so the island grows out of the notch.
    @State private var revealed = false

    var body: some View {
        let expanded = store.isExpanded
        let hiddenWidth = 2 * IslandMetrics.compactTopRadius + IslandMetrics.notch.width
        Group {
            if let meeting = store.current {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    IslandView(
                        meeting: meeting, now: context.date, lead: TimeInterval(store.leadSeconds), expanded: expanded,
                        onJoin: { store.join(meeting) }, onDismiss: { store.dismiss(meeting) }
                    )
                }
            }
        }
        .islandSurface(expanded: expanded, width: expanded ? nil : (revealed ? nil : hiddenWidth))
        // The window's left edge is where the expanded frame starts; collapsed sits
        // 6pt further right so both keep their left wall on the notch's edge.
        .padding(.leading, expanded ? 0 : IslandMetrics.expandedTopRadius - IslandMetrics.compactTopRadius)
        .animation(.easeOut(duration: 0.28), value: expanded)
        .animation(.spring(duration: 0.5, bounce: 0.3), value: revealed)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: store.current != nil) {
            guard store.current != nil else {
                revealed = false
                return
            }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            revealed = true
        }
    }
}

/// The island's content for one meeting at one instant; `now` comes from a
/// TimelineView live and is fixed in RenderPreview.
struct IslandView: View {
    let meeting: Meeting
    let now: Date
    let lead: TimeInterval
    let expanded: Bool
    var onJoin: () -> Void = {}
    var onDismiss: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: (expanded ? IslandMetrics.expandedTopRadius : IslandMetrics.compactTopRadius) + IslandMetrics.notch.width)
                CountdownBadge(meeting: meeting, now: now, lead: lead)
                    .frame(width: IslandMetrics.side)
            }
            .frame(height: IslandMetrics.notch.height)
            if expanded {
                MeetingDetails(meeting: meeting, onJoin: onJoin, onDismiss: onDismiss)
            }
        }
    }
}

/// Ring + countdown right of the notch, mirroring AgentIsland's Claude readout
/// on the other side.
struct CountdownBadge: View {
    let meeting: Meeting
    let now: Date
    let lead: TimeInterval

    var body: some View {
        let secondsLeft = meeting.start.timeIntervalSince(now)
        let countdown = Countdown.text(secondsLeft: secondsLeft)
        let tint = Theme.tint(secondsLeft: secondsLeft)
        HStack(spacing: 7) {
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: countdown == nil ? 1 : max(0.02, min(1, secondsLeft / lead)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25), value: secondsLeft)
                Image(systemName: countdown == nil ? "bell.fill" : "calendar")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(tint)
                if countdown == nil {
                    Circle().stroke(tint, lineWidth: 2).modifier(Ping())
                }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(meeting.title.uppercased())
                    .font(.system(size: 7.5, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(tint.opacity(0.85))
                    .lineLimit(1)
                Text(countdown ?? "NU")
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(countdown == nil ? tint : .white.opacity(0.95))
            }
            // Ends 6pt inside the island's right wall (side - top radius).
            .frame(width: 58, alignment: .leading)
        }
        .padding(.leading, IslandMetrics.badgeInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A ring that keeps rippling out of the badge once the meeting has started.
struct Ping: ViewModifier {
    @State private var out = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(out ? 1.4 : 1)
            .opacity(out ? 0 : 0.9)
            .onAppear {
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { out = true }
            }
    }
}

struct MeetingDetails: View {
    let meeting: Meeting
    let onJoin: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(meeting.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
            Spacer(minLength: 8)
            // Right-aligned, under the countdown: the pointer comes from there.
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Dölj", action: onDismiss).buttonStyle(IslandButtonStyle(prominent: false))
                if meeting.joinURL != nil {
                    Button("Anslut", action: onJoin).buttonStyle(IslandButtonStyle(prominent: true))
                }
            }
        }
        // 14pt to the side walls (NotchShape insets them) plus a 14pt margin,
        // so the buttons clear the 24pt bottom corners.
        .padding(.horizontal, 28)
        .padding(.top, 6)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var subtitle: String {
        let time = "\(meeting.start.formatted(date: .omitted, time: .shortened))–\(meeting.end.formatted(date: .omitted, time: .shortened))"
        return meeting.location.map { "\(time) · \($0)" } ?? time
    }
}

struct IslandButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(height: 24)
            .foregroundStyle(prominent ? Color.black : Color.white)
            .background(prominent ? Theme.accent : Color.white.opacity(0.12), in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

// MARK: - Window

extension Timer {
    /// A repeating main-thread timer that keeps firing while a menu is open or
    /// a control is tracking the mouse (`scheduledTimer` only runs in the
    /// default run-loop mode).
    static func onMain(every interval: TimeInterval, _ block: @escaping @MainActor @Sendable () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { block() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

/// A borderless panel pinned to the top of the notch screen. It is ordered in
/// only while there is a meeting to show, never resizes (SwiftUI animates the
/// island inside it, as in AgentIsland), and ignores the mouse unless expanded:
/// hover is polled, so collapsed it never steals a click from AgentIsland or
/// the menu bar beneath it.
@MainActor
final class IslandWindowController {
    private let window: NSPanel
    private let store: MeetingStore
    private var observers: Set<AnyCancellable> = []
    private var hoverTimer: Timer?
    private var leftAt: Date?

    init(store: MeetingStore) {
        self.store = store
        window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: IslandRootView().environmentObject(store))
        window.isFloatingPanel = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.animationBehavior = .none
        window.ignoresMouseEvents = true

        store.$current
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] visible in MainActor.assumeIsolated { self?.setVisible(visible) } }
            .store(in: &observers)
        store.$isExpanded
            .removeDuplicates()
            .sink { [weak self] expanded in MainActor.assumeIsolated { self?.window.ignoresMouseEvents = !expanded } }
            .store(in: &observers)
        // Plugging in a display shifts the notch screen's global frame.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
    }

    private func setVisible(_ visible: Bool) {
        hoverTimer?.invalidate()
        hoverTimer = nil
        leftAt = nil
        if visible {
            reposition()
            window.orderFrontRegardless()
            hoverTimer = Timer.onMain(every: 0.1) { [weak self] in self?.updateHover() }
        } else {
            store.isExpanded = false
            window.orderOut(nil)
        }
    }

    /// Exactly the expanded island's size: clipShape keeps the edge stroke
    /// inside, and no transparent margin is left to swallow clicks.
    private func reposition() {
        guard let screen = NSScreen.island else { return }
        let size = IslandMetrics.expanded
        window.setFrame(
            NSRect(
                x: screen.notchMinX - IslandMetrics.expandedTopRadius,
                y: screen.frame.maxY - size.height,
                width: size.width,
                height: size.height
            ),
            display: true
        )
    }

    private func updateHover() {
        guard let screen = NSScreen.island else { return }
        let mouse = NSEvent.mouseLocation
        let notch = screen.islandNotchSize
        // In the top strip (notch height + 3, as AgentIsland polls it) each
        // island only owns its own side of the notch, and the notch belongs to
        // neither: this one opens and stays open only right of it, AgentIsland
        // (one-sided) only left of it. So the two never stay expanded together.
        let notchMaxX = screen.notchMinX + notch.width
        let inTopStrip = mouse.y >= screen.frame.maxY - notch.height - 3
        if !store.isExpanded {
            let hotspot = NSRect(
                x: notchMaxX,
                y: screen.frame.maxY - notch.height - 3,
                width: IslandMetrics.side + 6,
                height: notch.height + 6
            )
            if hotspot.contains(mouse) {
                store.isExpanded = true
                window.orderFrontRegardless()   // above AgentIsland's window, for the clicks
            }
            return
        }
        let expanded = IslandMetrics.expanded
        let panel = NSRect(
            x: window.frame.minX,
            y: window.frame.maxY - expanded.height,
            width: expanded.width,
            height: expanded.height
        )
        if panel.insetBy(dx: -6, dy: -6).contains(mouse) && !(inTopStrip && mouse.x < notchMaxX) {
            leftAt = nil
        } else if let leftAt, Date().timeIntervalSince(leftAt) >= 0.2 {
            self.leftAt = nil
            store.isExpanded = false
        } else if leftAt == nil {
            leftAt = Date()
        }
    }
}

import AppKit
import Combine
import EventKit
import ServiceManagement

enum CalendarSource: String, CaseIterable, Identifiable {
    case eventKit, graph

    var id: Self { self }

    var label: String {
        switch self {
        case .eventKit: "macOS Kalender"
        case .graph: "Outlook (Microsoft Graph)"
        }
    }
}

/// The single source of truth: settings, the meetings ahead, and which one the
/// island shows. Owned by AppDelegate; views and the island window only read it
/// and call its methods.
@MainActor
final class MeetingStore: ObservableObject {
    static let leadChoices = [30, 60, 120, 300]

    @Published var source: CalendarSource {
        didSet {
            UserDefaults.standard.set(source.rawValue, forKey: "source")
            meetings = []
            problem = nil
            refresh()
        }
    }
    @Published var leadSeconds: Int {
        didSet {
            UserDefaults.standard.set(leadSeconds, forKey: "leadSeconds")
            tick()
        }
    }
    @Published var showMenuBarIcon: Bool {
        didSet { UserDefaults.standard.set(showMenuBarIcon, forKey: "showMenuBarIcon") }
    }
    /// Off: the last five seconds flash the island. On: the island also opens
    /// into a big flashing card (see isChaos), and chimes from 10 seconds left
    /// (see playChaosChimeIfDue).
    @Published var chaosMode: Bool {
        didSet { UserDefaults.standard.set(chaosMode, forKey: "chaosMode") }
    }
    @Published var graphClientID: String {
        didSet { UserDefaults.standard.set(graphClientID, forKey: "graphClientID") }
    }
    @Published var graphTenant: String {
        didSet { UserDefaults.standard.set(graphTenant, forKey: "graphTenant") }
    }
    @Published private(set) var graphAccount: String? {
        didSet { UserDefaults.standard.set(graphAccount, forKey: "graphAccount") }
    }

    @Published private(set) var meetings: [Meeting] = []
    /// The meeting the island shows right now, if any.
    @Published private(set) var current: Meeting?
    /// Why meetings can't be read right now; shown in Settings and the menu.
    @Published private(set) var problem: String?
    @Published private(set) var calendarAccess = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var launchAtLoginError: String?
    /// Island hover state, driven by IslandWindowController.
    @Published var isExpanded = false
    /// Meetings the user said "Har koll" to: still counted down, but quietly
    /// (no flashing, no pulse at the start).
    @Published private(set) var acknowledged: Set<String> = []

    private let graph = GraphClient()
    private var eventStore = EKEventStore()
    private var askedForCalendarAccess = false
    private var isFetchingGraph = false
    private var dismissed: Set<String> = []
    private var demo: Meeting?
    private var chaosChimes: (meetingID: String, played: Set<Int>)?
    private var timers: [Timer] = []
    private var activity: NSObjectProtocol?

    init() {
        let defaults = UserDefaults.standard
        source = CalendarSource(rawValue: defaults.string(forKey: "source") ?? "") ?? .eventKit
        let lead = defaults.integer(forKey: "leadSeconds")
        leadSeconds = Self.leadChoices.contains(lead) ? lead : 60
        showMenuBarIcon = defaults.object(forKey: "showMenuBarIcon") as? Bool ?? true
        chaosMode = defaults.bool(forKey: "chaosMode")
        graphClientID = defaults.string(forKey: "graphClientID") ?? ""
        graphTenant = defaults.string(forKey: "graphTenant") ?? ""
        graphAccount = defaults.string(forKey: "graphAccount")
    }

    func start() {
        // App Nap would otherwise let the 1 s timer slip by many seconds while
        // the island is hidden, and the countdown would show up late.
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Meeting countdown"
        )
        graph.load()
        timers = [
            Timer.onMain(every: 1) { [weak self] in self?.tick() },
            Timer.onMain(every: 120) { [weak self] in self?.refresh() }
        ]
        let refreshOnMain: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main, using: refreshOnMain)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: refreshOnMain)
        refresh()
    }

    /// Every second: pick the meeting the island should show.
    func tick() {
        let candidates = demo.map { meetings + [$0] } ?? meetings
        let next = Countdown.meetingToShow(candidates, now: Date(), lead: TimeInterval(leadSeconds), dismissed: dismissed)
        if next != current { current = next }
    }

    /// Chaos mode's sound: a chime at 10, 7, 4 and 1 seconds left, each once,
    /// until "Har koll". Called 10 times a second while the island is up, so a
    /// chime lands on its digit.
    func playChaosChimeIfDue(now: Date) {
        guard chaosMode, let current, !acknowledged.contains(current.id),
              let chime = Countdown.chime(secondsLeft: current.start.timeIntervalSince(now))
        else { return }
        var played = chaosChimes?.meetingID == current.id ? chaosChimes?.played ?? [] : []
        guard played.insert(chime).inserted else { return }
        chaosChimes = (current.id, played)
        NSSound(named: NSSound.Name("Glass"))?.play()
    }

    /// Chaos mode is on, the meeting is in its last five seconds and nobody
    /// has said "Har koll" yet.
    func isChaos(_ meeting: Meeting, now: Date) -> Bool {
        chaosMode && !acknowledged.contains(meeting.id)
            && Countdown.stage(secondsLeft: meeting.start.timeIntervalSince(now)) == .alarm
    }

    /// Reloads meetings from the selected source: at launch, every 2 minutes,
    /// on wake, and whenever macOS Calendar reports a change.
    func refresh() {
        let now = Date()
        let from = now.addingTimeInterval(-10 * 60)
        let to = now.addingTimeInterval(12 * 3600)
        switch source {
        case .eventKit:
            let access = EKEventStore.authorizationStatus(for: .event)
            if access == .fullAccess, calendarAccess != .fullAccess {
                // Granted since the store was made (prompt or System Settings);
                // a store from before the grant can stay empty.
                eventStore = EKEventStore()
            }
            calendarAccess = access
            switch calendarAccess {
            case .fullAccess:
                meetings = EventKitSource.meetings(in: eventStore, from: from, to: to)
                problem = nil
            case .notDetermined:
                meetings = []
                problem = "MeetingIsland behöver åtkomst till Kalender."
                if !askedForCalendarAccess { requestCalendarAccess() }
            default:
                meetings = []
                problem = "MeetingIsland har inte åtkomst till Kalender. Slå på den under Integritet och säkerhet → Kalendrar."
            }
            tick()
        case .graph:
            guard graph.isSignedIn else {
                meetings = []
                problem = "Logga in med Microsoft under Inställningar."
                tick()
                return
            }
            guard !isFetchingGraph else { return }
            isFetchingGraph = true
            Task {
                defer { isFetchingGraph = false }
                do {
                    let fetched = try await graph.meetings(from: from, to: to, clientID: graphClientID, tenant: graphTenant)
                    if source == .graph {
                        meetings = fetched
                        problem = nil
                    }
                } catch is CancellationError {
                    // Signed out while this was in flight; graphSignOut() already reset things.
                } catch {
                    // Keep the last good meetings: a network blip mustn't drop a countdown.
                    if !graph.isSignedIn {
                        graphAccount = nil
                        meetings = []
                    }
                    if source == .graph { problem = "Outlook: \(error.localizedDescription)" }
                }
                tick()
            }
        }
    }

    func requestCalendarAccess() {
        askedForCalendarAccess = true
        // A bare `swift run` binary has no Info.plist with the usage text, and
        // asking would crash it.
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            problem = "Starta appen med ./run.sh – Kalender-åtkomst kräver appaketet."
            return
        }
        eventStore.requestFullAccessToEvents { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// The first meeting that hasn't started yet, for Settings and the menu.
    var nextMeeting: Meeting? {
        let now = Date()
        return meetings.filter { $0.start > now }.min { $0.start < $1.start }
    }

    func startDemo() {
        let start = Date().addingTimeInterval(TimeInterval(leadSeconds))
        demo = Meeting(
            id: "demo-\(UUID().uuidString)", title: "Testmöte", start: start,
            end: start.addingTimeInterval(30 * 60), location: "Exempelrummet", joinURL: nil
        )
        tick()
    }

    func dismiss(_ meeting: Meeting) {
        dismissed.insert(meeting.id)
        if demo?.id == meeting.id { demo = nil }
        tick()
    }

    func acknowledge(_ meeting: Meeting) {
        acknowledged.insert(meeting.id)
    }

    func join(_ meeting: Meeting) {
        if let url = meeting.joinURL { NSWorkspace.shared.open(url) }
        dismiss(meeting)
    }

    // MARK: Microsoft Graph sign-in

    var graphSignedIn: Bool { graph.isSignedIn }

    var graphConfigIsValid: Bool {
        Graph.clientID(graphClientID) != nil && Graph.tenantPath(graphTenant) != nil
    }

    func graphSignInURL() -> URL? {
        graph.signInURL(clientID: graphClientID, tenant: graphTenant)
    }

    func completeGraphSignIn(_ callback: URL) async {
        do {
            let account = try await graph.completeSignIn(callback: callback, clientID: graphClientID, tenant: graphTenant)
            graphAccount = account ?? "Microsoft-konto"
            problem = nil
            refresh()
        } catch {
            reportSignInError(error)
        }
    }

    func reportSignInError(_ error: Error) {
        problem = "Inloggning: \(error.localizedDescription)"
    }

    func graphSignOut() {
        graph.signOut()
        graphAccount = nil
        refresh()
    }

    // MARK: Start with macOS

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    var launchAtLoginNeedsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    func setLaunchAtLogin(_ enabled: Bool) {
        objectWillChange.send()
        launchAtLoginError = nil
        do {
            if enabled {
                // A login item pointing into .build would run whatever was last
                // built there at every login.
                guard Self.isInstalled else {
                    launchAtLoginError = "Installera först med ./run.sh --install och slå på det här i kopian i ~/Applications."
                    return
                }
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginError = error.localizedDescription
        }
    }

    private static var isInstalled: Bool {
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
    }
}

/// macOS Calendar via EventKit: whatever accounts are added in System Settings
/// (an Exchange account brings the Outlook calendar along).
enum EventKitSource {
    static func meetings(in store: EKEventStore, from: Date, to: Date) -> [Meeting] {
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            guard !event.isAllDay, event.status != .canceled,
                  event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined,
                  let start = event.startDate, let end = event.endDate
            else { return nil }
            let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Meeting(
                id: "\(event.calendarItemIdentifier)|\(start.timeIntervalSince1970)",
                title: title.isEmpty ? "(Utan titel)" : title,
                start: start,
                end: end,
                location: location?.isEmpty == false ? location : nil,
                joinURL: JoinLink.find(in: [event.url?.absoluteString, location, event.notes])
            )
        }
    }
}

import AppKit
import Combine
import EventKit
import ServiceManagement

enum CalendarSource: String, CaseIterable, Identifiable {
    case eventKit, graph

    var id: Self { self }

    var label: String {
        switch self {
        case .eventKit: L("macOS Kalender", "macOS Calendar")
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
    /// 0: the same lead as other meetings.
    static let inPersonLeadChoices = [0, 300, 600, 900]

    @Published var language: Language {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "language")
            // Texts already made in the old language: untitled meetings and
            // `problem` come back in the new one.
            launchAtLoginError = nil
            refresh()
        }
    }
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
    /// The lead for meetings with a place, with or without a link (see Meeting.isInPerson).
    @Published var inPersonLeadSeconds: Int {
        didSet {
            UserDefaults.standard.set(inPersonLeadSeconds, forKey: "inPersonLeadSeconds")
            tick()
        }
    }
    /// Join Teams meetings in the Teams app, without the browser in between.
    @Published var opensTeamsApp: Bool {
        didSet { UserDefaults.standard.set(opensTeamsApp, forKey: "opensTeamsApp") }
    }
    /// macOS calendars whose events get no countdown. The hidden ones are what's
    /// saved, so a new calendar counts, and so does one whose identifier changed
    /// after a full sync: a countdown too many beats a missed meeting.
    @Published var hiddenCalendars: Set<String> {
        didSet {
            UserDefaults.standard.set(hiddenCalendars.sorted(), forKey: "hiddenCalendars")
            refresh()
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
    /// The calendars in macOS Calendar, for the picker in Settings.
    @Published private(set) var calendars: [CalendarInfo] = []
    /// The meeting the island shows right now, if any.
    @Published private(set) var current: Meeting?
    /// Why meetings can't be read right now; shown in Settings and the menu,
    /// and as a warning icon in the menu bar.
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
    /// Hidden while still in their longer in-person lead (see hide).
    private var hiddenEarly: Set<String> = []
    private var demo: Meeting?
    private var chaosChimes: (meetingID: String, played: Set<Int>)?
    private var timers: [Timer] = []
    private var activity: NSObjectProtocol?

    init() {
        let defaults = UserDefaults.standard
        language = .current
        source = CalendarSource(rawValue: defaults.string(forKey: "source") ?? "") ?? .eventKit
        let lead = defaults.integer(forKey: "leadSeconds")
        leadSeconds = Self.leadChoices.contains(lead) ? lead : 60
        let inPersonLead = defaults.object(forKey: "inPersonLeadSeconds") as? Int ?? 900
        inPersonLeadSeconds = Self.inPersonLeadChoices.contains(inPersonLead) ? inPersonLead : 900
        opensTeamsApp = defaults.object(forKey: "opensTeamsApp") as? Bool ?? true
        hiddenCalendars = Set(defaults.stringArray(forKey: "hiddenCalendars") ?? [])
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
            Timer.onMain(every: 300) { [weak self] in self?.syncAndRefresh() }
        ]
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncAndRefresh() }
        }
        syncAndRefresh()
    }

    /// At launch, every 5 minutes and on wake. macOS gets Exchange changes by
    /// push, and that connection can be dead for half an hour after the Mac has
    /// slept, so ask for a sync as well. What it finds arrives as
    /// EKEventStoreChanged, which only calls refresh(): a sync there could loop.
    private func syncAndRefresh() {
        if source == .eventKit, calendarAccess == .fullAccess { eventStore.refreshSourcesIfNecessary() }
        refresh()
    }

    /// Every second: pick the meeting the island should show.
    func tick() {
        let candidates = demo.map { meetings + [$0] } ?? meetings
        let next = Countdown.meetingToShow(candidates, now: Date(), dismissed: dismissed, lead: lead(for:))
        if next != current { current = next }
    }

    /// How long before its start a meeting shows up.
    func lead(for meeting: Meeting) -> TimeInterval {
        let early = meeting.isInPerson && !hiddenEarly.contains(meeting.id)
        return TimeInterval(early ? max(leadSeconds, inPersonLeadSeconds) : leadSeconds)
    }

    func clashes(with meeting: Meeting) -> [Meeting] {
        Countdown.clashes(with: meeting, in: meetings, dismissed: dismissed)
    }

    /// Chaos mode's sound: a chime at 10, 7, 4 and 1 seconds left, each once,
    /// until "Har koll". Skipped while the microphone is in use, so it doesn't
    /// chime into a call; the card still flashes. Called 10 times a second while
    /// the island is up, so a chime lands on its digit.
    func playChaosChimeIfDue(now: Date) {
        guard chaosMode, let current, !acknowledged.contains(current.id),
              let chime = Countdown.chime(secondsLeft: current.start.timeIntervalSince(now))
        else { return }
        var played = chaosChimes?.meetingID == current.id ? chaosChimes?.played ?? [] : []
        guard played.insert(chime).inserted else { return }
        chaosChimes = (current.id, played)
        if !Microphone.isInUse { NSSound(named: NSSound.Name("Glass"))?.play() }
    }

    /// Chaos mode is on, the meeting is in its last five seconds and nobody
    /// has said "Har koll" yet.
    func isChaos(_ meeting: Meeting, now: Date) -> Bool {
        chaosMode && !acknowledged.contains(meeting.id)
            && Countdown.stage(secondsLeft: meeting.start.timeIntervalSince(now)) == .alarm
    }

    /// Reloads meetings from the selected source: at launch, every 5 minutes,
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
                calendars = EventKitSource.calendars(in: eventStore)
                meetings = EventKitSource.meetings(in: eventStore, from: from, to: to, hidden: hiddenCalendars)
                problem = nil
            case .notDetermined:
                meetings = []
                problem = L("MeetingIsland behöver åtkomst till Kalender.", "MeetingIsland needs access to Calendar.")
                if !askedForCalendarAccess { requestCalendarAccess() }
            default:
                meetings = []
                problem = L("MeetingIsland har inte åtkomst till Kalender. Slå på den under Integritet och säkerhet → Kalendrar.", "MeetingIsland doesn't have access to Calendar. Turn it on under Privacy & Security → Calendars.")
            }
            tick()
        case .graph:
            guard graph.isSignedIn else {
                meetings = []
                problem = L("Logga in med Microsoft under Inställningar.", "Sign in with Microsoft in Settings.")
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
            problem = L("Starta appen med ./run.sh – Kalender-åtkomst kräver appaketet.", "Start the app with ./run.sh – Calendar access needs the app bundle.")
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

    /// Ongoing and coming meetings, for the menu. Dismissed ones are included:
    /// the menu is the way back to their links.
    var meetingsAhead: [Meeting] {
        let now = Date()
        return meetings.filter { $0.end > now }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    func startDemo() {
        let start = Date().addingTimeInterval(TimeInterval(leadSeconds))
        demo = Meeting(
            id: "demo-\(UUID().uuidString)", title: L("Testmöte", "Test meeting"), start: start,
            end: start.addingTimeInterval(30 * 60), location: nil, joinURL: nil
        )
        tick()
    }

    /// "Dölj": gone for good, except for a meeting in person that is on screen
    /// early. That one comes back for the usual countdown.
    func hide(_ meeting: Meeting) {
        guard meeting.start.timeIntervalSinceNow > TimeInterval(leadSeconds) else { return dismiss(meeting) }
        hiddenEarly.insert(meeting.id)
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
        if let url = meeting.joinURL {
            let app = opensTeamsApp ? JoinLink.teamsAppURL(url) : nil
            let opened = app.map { NSWorkspace.shared.urlForApplication(toOpen: $0) != nil && NSWorkspace.shared.open($0) } ?? false
            if !opened { NSWorkspace.shared.open(url) }
        }
        // From the menu a meeting can be opened hours ahead: keep that countdown.
        if meeting.start.timeIntervalSinceNow <= Countdown.joinedWindow { dismiss(meeting) }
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
            graphAccount = account
            problem = nil
            refresh()
        } catch {
            reportSignInError(error)
        }
    }

    func reportSignInError(_ error: Error) {
        problem = L("Inloggning: \(error.localizedDescription)", "Sign-in: \(error.localizedDescription)")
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
                    launchAtLoginError = L("Installera först med ./run.sh --install och slå på det här i kopian i ~/Applications.", "Install first with ./run.sh --install, then turn this on in the copy in ~/Applications.")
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

/// One macOS calendar, for the picker in Settings.
struct CalendarInfo: Equatable, Identifiable {
    let id: String
    let title: String
    let account: String
}

/// macOS Calendar via EventKit: whatever accounts are added in System Settings
/// (an Exchange account brings the Outlook calendar along).
enum EventKitSource {
    static func calendars(in store: EKEventStore) -> [CalendarInfo] {
        store.calendars(for: .event)
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "") }
            .sorted { ($0.account, $0.title, $0.id) < ($1.account, $1.title, $1.id) }
    }

    /// Without all-day, cancelled and declined events, time marked as free, and
    /// events in `hidden` calendars.
    static func meetings(in store: EKEventStore, from: Date, to: Date, hidden: Set<String>) -> [Meeting] {
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            let response = event.attendees?.first(where: \.isCurrentUser)?.participantStatus
            guard !event.isAllDay, event.status != .canceled, event.availability != .free,
                  !hidden.contains(event.calendar?.calendarIdentifier ?? ""),
                  response != .declined,
                  let start = event.startDate, let end = event.endDate
            else { return nil }
            let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Meeting(
                id: "\(event.calendarItemIdentifier)|\(start.timeIntervalSince1970)",
                title: title.isEmpty ? L("(Utan titel)", "(No title)") : title,
                start: start,
                end: end,
                location: location?.isEmpty == false ? location : nil,
                joinURL: JoinLink.find(in: [event.url?.absoluteString, location, event.notes]),
                isAnswered: response == .accepted || response == .tentative || event.organizer?.isCurrentUser == true || !event.hasAttendees
            )
        }
    }
}

import AuthenticationServices
import EventKit
import ServiceManagement
import SwiftUI

/// Which macOS calendars count, one switch each.
struct CalendarPicker: View {
    let calendars: [CalendarInfo]
    @Binding var hidden: Set<String>
    @State var isExpanded = false

    var body: some View {
        DisclosureGroup(L("Kalendrar som räknas (\(calendars.filter { !hidden.contains($0.id) }.count) av \(calendars.count))", "Calendars that count (\(calendars.filter { !hidden.contains($0.id) }.count) of \(calendars.count))"), isExpanded: $isExpanded) {
            ForEach(calendars) { calendar in
                Toggle(isOn: Binding(
                    get: { !hidden.contains(calendar.id) },
                    set: { counts in
                        if counts { hidden.remove(calendar.id) } else { hidden.insert(calendar.id) }
                    }
                )) {
                    Text(calendar.title)
                    Text(calendar.account)
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: MeetingStore
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var signingIn = false

    var body: some View {
        Form {
            Section(L("Kalender", "Calendar")) {
                Picker(L("Källa", "Source"), selection: $store.source) {
                    ForEach(CalendarSource.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                switch store.source {
                case .eventKit: eventKitRows
                case .graph: graphRows
                }
                if let problem = store.problem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                } else {
                    LabeledContent(
                        L("Nästa möte", "Next meeting"),
                        value: store.nextMeeting.map { "\($0.title), \(Format.when($0.start))" } ?? L("Inget de närmaste 12 timmarna", "None in the next 12 hours")
                    )
                }
            }

            Section(L("Nedräkning", "Countdown")) {
                Picker(L("Visa nedräkningen", "Show the countdown"), selection: $store.leadSeconds) {
                    Text(L("30 sekunder före", "30 seconds before")).tag(30)
                    Text(L("1 minut före", "1 minute before")).tag(60)
                    Text(L("2 minuter före", "2 minutes before")).tag(120)
                    Text(L("5 minuter före", "5 minutes before")).tag(300)
                }
                Picker(L("Möten på plats", "In-person meetings"), selection: $store.inPersonLeadSeconds) {
                    Text(L("Som andra möten", "Same as other meetings")).tag(0)
                    Text(L("5 minuter före", "5 minutes before")).tag(300)
                    Text(L("10 minuter före", "10 minutes before")).tag(600)
                    Text(L("15 minuter före", "15 minutes before")).tag(900)
                }
                Text(L("På plats är möten som har en plats, även om de också har en möteslänk.", "In-person meetings are those with a location, even if they also have a meeting link."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("Kaosläge de sista 5 sekunderna", "Chaos mode for the last 5 seconds"), isOn: $store.chaosMode)
                Text(L("Ett ljud vid 10, 7, 4 och 1 sekunder kvar, och de sista 5 sekunderna fälls ön ut till ett stort blinkande kort med jättesiffror. Klicka på kortet när du har koll. Ljudet hoppas över när mikrofonen används, till exempel i ett samtal.", "A sound at 10, 7, 4 and 1 seconds left, and for the last 5 seconds the island opens into a big flashing card with giant digits. Click the card when you've got it. The sound is skipped while the microphone is in use, for example in a call."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L("Visa testnedräkning", "Show test countdown")) { store.startDemo() }
            }

            Section("App") {
                Picker("Språk / Language", selection: $store.language) {
                    ForEach(Language.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle(L("Öppna Teams-möten direkt i Teams-appen", "Open Teams meetings directly in the Teams app"), isOn: $store.opensTeamsApp)
                Toggle(L("Starta med macOS", "Start with macOS"), isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
                if store.launchAtLoginNeedsApproval {
                    Button(L("Godkänn under Inloggningsobjekt…", "Approve under Login Items…")) { SMAppService.openSystemSettingsLoginItems() }
                }
                if let error = store.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Toggle(L("Visa ikon i menyraden", "Show icon in the menu bar"), isOn: $store.showMenuBarIcon)
                if !store.showMenuBarIcon {
                    Text(L("Öppna MeetingIsland igen (t.ex. via Spotlight) för att komma tillbaka hit. Utan ikonen syns det inte om kalendern slutar gå att läsa.", "Open MeetingIsland again (e.g. with Spotlight) to get back here. Without the icon, nothing shows if the calendar can no longer be read."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        // Made anew in the new language: SwiftUI keeps the old text in views whose
        // inputs didn't change, like the radio buttons.
        .id(store.language)
        .frame(width: 500, height: 780)
    }

    @ViewBuilder private var eventKitRows: some View {
        switch store.calendarAccess {
        case .fullAccess:
            Label(L("Åtkomst till Kalender är beviljad", "Calendar access is granted"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            CalendarPicker(calendars: store.calendars, hidden: $store.hiddenCalendars)
        case .notDetermined:
            Button(L("Ge åtkomst till Kalender", "Allow access to Calendar")) { store.requestCalendarAccess() }
        default:
            Button(L("Öppna Integritet och säkerhet → Kalendrar…", "Open Privacy & Security → Calendars…")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        Text(L("Visar möten från kalendrarna i appen Kalender, utom tid som är markerad som ledig. Lägg till jobbkontot under Systeminställningar → Internetkonton → Microsoft Exchange så kommer Outlook-mötena med.", "Shows meetings from the calendars in the Calendar app, except time marked as free. Add your work account under System Settings → Internet Accounts → Microsoft Exchange to include your Outlook meetings."))
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var graphRows: some View {
        TextField("Application (client) ID", text: $store.graphClientID, prompt: Text("00000000-0000-0000-0000-000000000000"))
            .disabled(store.graphSignedIn)
        TextField("Directory (tenant) ID", text: $store.graphTenant, prompt: Text("organizations"))
            .disabled(store.graphSignedIn)
        if store.graphSignedIn {
            LabeledContent(L("Inloggad som", "Signed in as"), value: store.graphAccount ?? L("Microsoft-konto", "Microsoft account"))
            Button(L("Logga ut", "Sign out")) { store.graphSignOut() }
        } else {
            Button(signingIn ? L("Loggar in…", "Signing in…") : L("Logga in med Microsoft", "Sign in with Microsoft")) {
                Task { await signIn() }
            }
            .disabled(signingIn || !store.graphConfigIsValid)
        }
        Text(L("Kräver en app-registrering i Entra ID med plattformen ”Mobile and desktop applications”, redirect-URI meetingisland://auth och den delegerade behörigheten Calendars.Read. Steg för steg i README.", "Requires an app registration in Entra ID with the “Mobile and desktop applications” platform, the redirect URI meetingisland://auth and the delegated permission Calendars.Read. Step by step in the README."))
            .font(.caption).foregroundStyle(.secondary)
            .textSelection(.enabled)
    }

    private func signIn() async {
        guard let url = store.graphSignInURL() else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            let callback = try await webAuthenticationSession.authenticate(
                using: url,
                callback: .customScheme(GraphClient.callbackScheme),
                preferredBrowserSession: .shared,
                additionalHeaderFields: [:]
            )
            await store.completeGraphSignIn(callback)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // Closed by the user: nothing to report.
        } catch {
            store.reportSignInError(error)
        }
    }
}

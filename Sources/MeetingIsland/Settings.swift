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
        DisclosureGroup("Kalendrar som räknas (\(calendars.filter { !hidden.contains($0.id) }.count) av \(calendars.count))", isExpanded: $isExpanded) {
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
            Section("Kalender") {
                Picker("Källa", selection: $store.source) {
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
                        "Nästa möte",
                        value: store.nextMeeting.map { "\($0.title), \(Format.when($0.start))" } ?? "Inget de närmaste 12 timmarna"
                    )
                }
            }

            Section("Nedräkning") {
                Picker("Visa nedräkningen", selection: $store.leadSeconds) {
                    Text("30 sekunder före").tag(30)
                    Text("1 minut före").tag(60)
                    Text("2 minuter före").tag(120)
                    Text("5 minuter före").tag(300)
                }
                Picker("Möten på plats", selection: $store.inPersonLeadSeconds) {
                    Text("Som andra möten").tag(0)
                    Text("5 minuter före").tag(300)
                    Text("10 minuter före").tag(600)
                    Text("15 minuter före").tag(900)
                }
                Text("På plats är möten som har en plats, även om de också har en möteslänk.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Kaosläge de sista 5 sekunderna", isOn: $store.chaosMode)
                Text("Ett ljud vid 10, 7, 4 och 1 sekunder kvar, och de sista 5 sekunderna fälls ön ut till ett stort blinkande kort med jättesiffror. Klicka på kortet när du har koll. Ljudet hoppas över när mikrofonen används, till exempel i ett samtal.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Visa testnedräkning") { store.startDemo() }
            }

            Section("App") {
                Toggle("Öppna Teams-möten direkt i Teams-appen", isOn: $store.opensTeamsApp)
                Toggle("Starta med macOS", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
                if store.launchAtLoginNeedsApproval {
                    Button("Godkänn under Inloggningsobjekt…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let error = store.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Toggle("Visa ikon i menyraden", isOn: $store.showMenuBarIcon)
                if !store.showMenuBarIcon {
                    Text("Öppna MeetingIsland igen (t.ex. via Spotlight) för att komma tillbaka hit. Utan ikonen syns det inte om kalendern slutar gå att läsa.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 780)
    }

    @ViewBuilder private var eventKitRows: some View {
        switch store.calendarAccess {
        case .fullAccess:
            Label("Åtkomst till Kalender är beviljad", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            CalendarPicker(calendars: store.calendars, hidden: $store.hiddenCalendars)
        case .notDetermined:
            Button("Ge åtkomst till Kalender") { store.requestCalendarAccess() }
        default:
            Button("Öppna Integritet och säkerhet → Kalendrar…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        Text("Visar möten från kalendrarna i appen Kalender, utom tid som är markerad som ledig. Lägg till jobbkontot under Systeminställningar → Internetkonton → Microsoft Exchange så kommer Outlook-mötena med.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var graphRows: some View {
        TextField("Application (client) ID", text: $store.graphClientID, prompt: Text("00000000-0000-0000-0000-000000000000"))
            .disabled(store.graphSignedIn)
        TextField("Directory (tenant) ID", text: $store.graphTenant, prompt: Text("organizations"))
            .disabled(store.graphSignedIn)
        if store.graphSignedIn {
            LabeledContent("Inloggad som", value: store.graphAccount ?? "Microsoft-konto")
            Button("Logga ut") { store.graphSignOut() }
        } else {
            Button(signingIn ? "Loggar in…" : "Logga in med Microsoft") {
                Task { await signIn() }
            }
            .disabled(signingIn || !store.graphConfigIsValid)
        }
        Text("Kräver en app-registrering i Entra ID med plattformen ”Mobile and desktop applications”, redirect-URI meetingisland://auth och den delegerade behörigheten Calendars.Read. Steg för steg i README.")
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

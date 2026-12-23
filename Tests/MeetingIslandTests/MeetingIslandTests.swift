import XCTest
@testable import MeetingIsland

final class MeetingIslandTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// The texts below are Swedish, whatever language the Mac has. Registered
    /// defaults are never saved.
    override func setUp() {
        UserDefaults.standard.register(defaults: ["language": "sv"])
    }

    private func meeting(_ id: String, startsIn seconds: TimeInterval, minutes: Double = 30, location: String? = nil, link: String? = nil) -> Meeting {
        let start = now.addingTimeInterval(seconds)
        return Meeting(
            id: id, title: id, start: start, end: start.addingTimeInterval(minutes * 60),
            location: location, joinURL: link.flatMap(URL.init(string:))
        )
    }

    /// One minute's lead, 15 for meetings in person.
    private func shown(_ meetings: [Meeting], dismissed: Set<String> = []) -> String? {
        Countdown.meetingToShow(meetings, now: now, dismissed: dismissed) { $0.isInPerson ? 900 : 60 }?.id
    }

    func testPicksTheMeetingInsideTheWindow() {
        XCTAssertNil(shown([meeting("later", startsIn: 61)]))
        XCTAssertEqual(shown([meeting("soon", startsIn: 60)]), "soon")
        XCTAssertEqual(shown([meeting("started", startsIn: -299)]), "started")
        XCTAssertNil(shown([meeting("old", startsIn: -300)]))
        XCTAssertNil(shown([meeting("over", startsIn: -60, minutes: 0.5)]))
        XCTAssertEqual(shown([meeting("started", startsIn: -120), meeting("next", startsIn: 30)]), "next")
        XCTAssertNil(shown([meeting("soon", startsIn: 30)], dismissed: ["soon"]))
        // Same start: the pick must not depend on the order the source returned.
        XCTAssertEqual(shown([meeting("b", startsIn: 30), meeting("a", startsIn: 30)]), "b")
        XCTAssertEqual(shown([meeting("a", startsIn: 30), meeting("b", startsIn: 30)]), "b")
    }

    func testInPersonMeetingsShowEarlierWithoutHidingOthers() {
        func room(_ seconds: TimeInterval) -> Meeting { meeting("room", startsIn: seconds, location: "Rum 3") }
        XCTAssertEqual(shown([room(900)]), "room")
        XCTAssertNil(shown([room(901)]))
        // An online meeting before it keeps its countdown and its NU, then the room is back.
        XCTAssertEqual(shown([room(330), meeting("online", startsIn: 30)]), "online")
        XCTAssertEqual(shown([room(300), meeting("online", startsIn: 0)]), "online")
        XCTAssertEqual(shown([room(140), meeting("online", startsIn: -160)]), "room")
        // Same start: the one already on screen stays, whatever its id.
        XCTAssertEqual(shown([room(60), meeting("z", startsIn: 60)]), "room")

        // A room counts with a Teams link too; Teams' own text isn't a room.
        func isInPerson(_ location: String?) -> Bool {
            meeting("x", startsIn: 0, location: location, link: "https://teams.microsoft.com/meet/1").isInPerson
        }
        for place in ["Rum 3", "Rum 3; Microsoft Teams-möte", "Microsoft Teams Meeting; Rum 3", "Rum 3 (Teams)", "Storgatan 1, Göteborg"] {
            XCTAssertTrue(isInPerson(place), place)
        }
        for other in [nil, "", "Microsoft Teams-möte", "Microsoft Teams Meeting", "Teams", "https://meet.example/1", "Microsoft Teams-möte; https://meet.example/1"] {
            XCTAssertFalse(isInPerson(other), other ?? "nil")
        }
    }

    @MainActor
    func testHidingAnInPersonMeetingEarlyKeepsTheUsualCountdown() {
        let store = MeetingStore()
        let start = Date().addingTimeInterval(600)
        let room = Meeting(id: "room", title: "room", start: start, end: start.addingTimeInterval(1800), location: "Rum 3", joinURL: nil)
        func isShown(secondsBefore: TimeInterval) -> Bool {
            Countdown.meetingToShow([room], now: start.addingTimeInterval(-secondsBefore), dismissed: [], lead: store.lead(for:)) != nil
        }
        XCTAssertTrue(isShown(secondsBefore: 600))
        store.hide(room)
        XCTAssertFalse(isShown(secondsBefore: 600))
        XCTAssertTrue(isShown(secondsBefore: TimeInterval(store.leadSeconds)))
    }

    func testClashesAreOtherMeetingsWithTheSameStart() {
        let current = meeting("a", startsIn: 30)
        let copy = Meeting(id: "a2", title: "a", start: current.start, end: current.end, location: nil, joinURL: nil)
        let all = [current, copy, meeting("b", startsIn: 30), meeting("c", startsIn: 30), meeting("later", startsIn: 31)]
        XCTAssertEqual(Countdown.clashes(with: current, in: all, dismissed: ["c"]).map(\.id), ["b"])
    }

    func testAnInviteCannotPoseAsAnotherMeeting() {
        func sprint(_ id: String, link: String?, accepted: Bool) -> Meeting {
            Meeting(id: id, title: "Sprint", start: now.addingTimeInterval(30), end: now.addingTimeInterval(1830),
                    location: nil, joinURL: link.flatMap(URL.init(string:)), isAnswered: accepted)
        }
        let fake = sprint("z", link: "https://zoom.us/j/666", accepted: false)
        for link in ["https://zoom.us/j/1", nil] {
            let real = sprint("a", link: link, accepted: true)
            XCTAssertEqual(shown([fake, real]), "a")
            XCTAssertEqual(shown([real, fake]), "a")
            XCTAssertEqual(Countdown.clashes(with: real, in: [real, fake], dismissed: []), [fake])
            XCTAssertEqual(Countdown.clashes(with: fake, in: [real, fake], dismissed: []), [real])
            // Nor by naming a room, which gives a longer lead.
            let fakeRoom = Meeting(id: "z", title: "Sprint", start: fake.start, end: fake.end, location: "Rum 3", joinURL: fake.joinURL)
            XCTAssertEqual(shown([fakeRoom, real]), "a")
            // The same meeting in two calendars is still one.
            XCTAssertEqual(Countdown.clashes(with: real, in: [real, sprint("b", link: link, accepted: false)], dismissed: []), [])
        }
    }

    @MainActor
    func testMenuRowsJoinOnlyWithALink() {
        let app = AppDelegate()
        let online = meeting("online", startsIn: 60, link: "https://teams.microsoft.com/meet/1")
        let row = app.meetingItem(online, now: now)
        XCTAssertNotNil(row.action)
        XCTAssertEqual(row.representedObject as? Meeting, online)
        XCTAssertNil(app.meetingItem(meeting("room", startsIn: 60), now: now).action)
        // A missing symbol name would leave an empty spot in the menu bar.
        XCTAssertNotNil(AppDelegate.menuBarIcon(problem: nil))
        XCTAssertNotNil(AppDelegate.menuBarIcon(problem: "x"))
    }

    func testMenuTitles() {
        let ongoing = meeting("Sprint", startsIn: -60)
        XCTAssertEqual(Format.menuTitle(ongoing, now: now), "Pågår till \(Format.when(ongoing.end))  Sprint")
        let next = meeting(String(repeating: "x", count: 60), startsIn: 60)
        XCTAssertEqual(Format.menuTitle(next, now: now), "\(Format.when(next.start))  \(String(repeating: "x", count: 49))…")
    }

    func testTextsFollowTheLanguage() {
        XCTAssertEqual(L("Dölj", "Hide"), "Dölj")
        UserDefaults.standard.register(defaults: ["language": "en"])
        XCTAssertEqual(L("Dölj", "Hide"), "Hide")
        XCTAssertEqual(Format.menuTitle(meeting("Sprint", startsIn: -60), now: now).prefix(6), "Until ")
        // Only the language changes: the Mac's region still decides 24-hour time.
        XCTAssertEqual(Language.en.locale.region, Locale.current.region)
        XCTAssertEqual(Language.en.locale.hourCycle, Locale.current.hourCycle)
    }

    func testCountdownText() {
        XCTAssertEqual(Countdown.text(secondsLeft: 300), "5:00")
        XCTAssertEqual(Countdown.text(secondsLeft: 60), "1:00")
        XCTAssertEqual(Countdown.text(secondsLeft: 41.2), "0:42")
        XCTAssertEqual(Countdown.text(secondsLeft: 0.01), "0:01")
        XCTAssertNil(Countdown.text(secondsLeft: 0))
        XCTAssertNil(Countdown.text(secondsLeft: -5))
    }

    func testCountdownStagesFollowTheDigitsShown() {
        XCTAssertEqual(Countdown.stage(secondsLeft: 31), .calm)       // 0:31
        XCTAssertEqual(Countdown.stage(secondsLeft: 30), .soon)       // 0:30
        XCTAssertEqual(Countdown.stage(secondsLeft: 15.5), .soon)     // 0:16
        XCTAssertEqual(Countdown.stage(secondsLeft: 15), .urgent)     // 0:15
        XCTAssertEqual(Countdown.stage(secondsLeft: 5.01), .urgent)   // 0:06
        XCTAssertEqual(Countdown.stage(secondsLeft: 5), .alarm)       // 0:05
        XCTAssertEqual(Countdown.stage(secondsLeft: 0.01), .alarm)    // 0:01
        XCTAssertEqual(Countdown.stage(secondsLeft: 0), .started)     // NU
        XCTAssertEqual(Countdown.stage(secondsLeft: -200), .started)
    }

    func testChaosChimesEveryThirdSecondFromTen() {
        XCTAssertNil(Countdown.chime(secondsLeft: 10.5))          // 0:11
        XCTAssertEqual(Countdown.chime(secondsLeft: 10), 10)      // 0:10
        XCTAssertEqual(Countdown.chime(secondsLeft: 9.2), 10)     // still 0:10
        XCTAssertNil(Countdown.chime(secondsLeft: 9))             // 0:09
        XCTAssertEqual(Countdown.chime(secondsLeft: 6.5), 7)
        XCTAssertEqual(Countdown.chime(secondsLeft: 4), 4)
        XCTAssertEqual(Countdown.chime(secondsLeft: 0.3), 1)
        XCTAssertNil(Countdown.chime(secondsLeft: 0))             // NU: silent
        XCTAssertNil(Countdown.chime(secondsLeft: -3))
    }

    func testCoreAudioListsProcesses() {
        // Empty means the question failed, and chimes would sound in every call.
        XCTAssertFalse(Microphone.processes.isEmpty)
    }

    func testJoinLinkOnlyTrustsMeetingServices() {
        let teams = JoinLink.find(in: [nil, "Rum 3", "Anslut: <https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0?context=%7b%7d>"])
        XCTAssertEqual(teams?.host(), "teams.microsoft.com")
        XCTAssertEqual(
            JoinLink.find(in: ["https://eur02.safelinks.protection.outlook.com/?url=https%3A%2F%2Fus02web.zoom.us%2Fj%2F123&data=x"])?.absoluteString,
            "https://us02web.zoom.us/j/123"
        )
        // Link text that is itself a URL, followed by its Safe Links href.
        XCTAssertEqual(
            JoinLink.find(in: ["Anslut till: https://teams.microsoft.com/meet/1234567890?p=AbC123<https://eur02.safelinks.protection.outlook.com/ap/t-1/?url=https%3A%2F%2Fteams.microsoft.com%2Fmeet%2F1234567890%3Fp%3DAbC123&data=x>\r\nMötes-ID"])?.absoluteString,
            "https://teams.microsoft.com/meet/1234567890?p=AbC123"
        )
        XCTAssertNil(JoinLink.find(in: [
            "http://teams.microsoft.com/l/x",
            "https://evil.example/teams.microsoft.com",
            "https://teams.microsoft.com.evil.example/x",
            "https://teams.microsoft.com@evil.example/x"
        ]))
    }

    func testServiceFollowsTheHost() {
        func service(_ link: String) -> String? { URL(string: link).flatMap(JoinLink.service) }
        XCTAssertEqual(service("https://us02web.zoom.us/j/123"), "zoom.us")
        XCTAssertEqual(service("https://Contoso.Webex.com/meet/anna"), "webex.com")
        XCTAssertEqual(service("https://meet.google.com/abc-defg-hij"), "meet.google.com")
        XCTAssertNil(service("https://zoom.us.evil.example/j/123"))
        XCTAssertNil(service("https://notzoom.us/j/123"))
    }

    func testOnlyJoinPagesCountAsMeetings() {
        func isMeeting(_ link: String) -> Bool { URL(string: link).map(JoinLink.isMeeting) ?? false }
        for link in [
            "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0?context=%7b%7d",
            "https://teams.microsoft.com/l/meetup-join/19%253ameeting_abc%2540thread.v2/0",
            "https://teams.microsoft.com:443/meet/123?p=AbC",
            "https://teams.live.com/meet/123",
            "https://teams.cloud.microsoft/meet/123",
            "https://events.teams.microsoft.com/event/abc@def",
            "https://us02web.zoom.us/j/123?pwd=abc",
            "https://zoom.us/my/anna",
            "https://meet.google.com/abc-defg-hij",
            "https://meet.google.com/abc-defg-hij?authuser=0",
            "https://meet.google.com/lookup/abc123",
            "https://contoso.webex.com/contoso/j.php?MTID=m123",
            "https://whereby.com/anna"
        ] {
            XCTAssertTrue(isMeeting(link), link)
        }
        for link in [
            "https://teams.microsoft.com/l/auth/signoutdialog",
            "https://teams.microsoft.com/l/meetup-join/../auth/signoutdialog",
            "https://teams.microsoft.com/l/meetup-join/%2e%2e/auth/signoutdialog",
            "https://teams.microsoft.com/l/meetup-join/%252e%252e/chat",
            "https://teams.microsoft.com/l/meetup-join/%25252e%25252e/chat",
            // An escape that isn't UTF-8 stops the decoding before the dots.
            "https://teams.microsoft.com/l/meetup-join/%ff/%2e%2e/%2e%2e/chat",
            "https://zoom.us/j/%ff/%2e%2e/%2e%2e/signout",
            "https://zoom.us/j/%25ff/%252e%252e/%252e%252e/signout",
            "https://zoom.us/j/%" + String(repeating: "25", count: 1000) + "2e",
            "https://meet.google.com/linkredirect?dest=https://evil.example",
            "https://contoso.webex.com/x?url=https%3A%2F%2Fevil.example",
            "https://contoso.webex.com/x?url=%252F%252Fevil.example",
            "https://whereby.com//evil.example",
            "https://zoom.us/signout",
            "https://evil.example%2F.zoom.us/j/123",
            "https://evil.example%23.meet.google.com/abc",
            "https://evil.example@zoom.us/j/123",
            "https://zoom.us:8443/j/123"
        ] {
            XCTAssertFalse(isMeeting(link), link)
        }
        // A page that isn't a meeting doesn't hide the join link after it.
        XCTAssertEqual(
            JoinLink.find(in: ["https://zoom.us/u/abc https://zoom.us/j/123"])?.absoluteString,
            "https://zoom.us/j/123"
        )
    }

    func testTeamsLinksOpenInTheApp() {
        func app(_ link: String) -> String? { URL(string: link).flatMap(JoinLink.teamsAppURL)?.absoluteString }
        XCTAssertEqual(app("https://teams.microsoft.com/meet/1234567890?p=AbC123"), "msteams:/meet/1234567890?p=AbC123")
        XCTAssertEqual(
            app("https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0?context=%7b%22Tid%22%3a%221%22%7d"),
            "msteams:/l/meetup-join/19%3ameeting_abc%40thread.v2/0?context=%7b%22Tid%22%3a%221%22%7d"
        )
        for other in [
            "https://us02web.zoom.us/j/123",
            "https://teams.live.com/meet/123",
            "http://teams.microsoft.com/meet/123",
            "https://teams.microsoft.com.evil.example/meet/123",
            "https://teams.microsoft.com/l/auth/signoutdialog",
            "https://teams.microsoft.com/l/meetup-join/../auth/signoutdialog",
            "https://teams.microsoft.com/l/meetup-join/%2e%2e/auth/signoutdialog",
            "https://teams.microsoft.com/l/meetup-join/%252e%252e/chat",
            "https://teams.microsoft.com/l/meetup-join/%ff/%2e%2e/chat",
            "https://teams.microsoft.com/l/meetup-join/%25ff/%252e%252e/%252e%252e/chat"
        ] {
            XCTAssertNil(app(other), other)
        }
    }

    func testGraphCalendarViewParsing() throws {
        let json = """
        {"value":[
          {"id":"a","subject":"Sprint","start":{"dateTime":"2026-11-27T13:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T13:30:00.0000000","timeZone":"UTC"},"isAllDay":false,"isCancelled":false,"responseStatus":{"response":"accepted"},"location":{"displayName":"Rum Göteborg"},"onlineMeeting":{"joinUrl":"https://teams.microsoft.com/l/meetup-join/abc"}},
          {"id":"b","subject":"Inställt","start":{"dateTime":"2026-11-27T14:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T14:30:00.0000000","timeZone":"UTC"},"isCancelled":true},
          {"id":"c","subject":"Nej tack","start":{"dateTime":"2026-11-27T15:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T15:30:00.0000000","timeZone":"UTC"},"responseStatus":{"response":"declined"}},
          {"id":"d","subject":"Semester","start":{"dateTime":"2026-11-27T00:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-28T00:00:00.0000000","timeZone":"UTC"},"isAllDay":true},
          {"id":"e","subject":null,"start":{"dateTime":"2026-11-27T16:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T16:15:00.0000000","timeZone":"UTC"},"location":{"displayName":""},"onlineMeeting":null,"body":{"contentType":"text","content":"Hej!\\r\\nJoin Zoom Meeting\\r\\nhttps://us02web.zoom.us/j/123?pwd=abc\\r\\n"}},
          {"id":"f","subject":"Okänd zon","start":{"dateTime":"2026-11-27T17:00:00.0000000","timeZone":"W. Europe Standard Time"},"end":{"dateTime":"2026-11-27T17:30:00.0000000","timeZone":"W. Europe Standard Time"}},
          {"id":"g","subject":"Lunch","showAs":"free","start":{"dateTime":"2026-11-27T11:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T12:00:00.0000000","timeZone":"UTC"}}
        ]}
        """
        let meetings = try Graph.meetings(from: Data(json.utf8))
        XCTAssertEqual(meetings.map(\.title), ["Sprint", "(Utan titel)"])
        XCTAssertEqual(meetings[0].start, ISO8601DateFormatter().date(from: "2026-11-27T13:00:00Z"))
        XCTAssertEqual(meetings[0].end, ISO8601DateFormatter().date(from: "2026-11-27T13:30:00Z"))
        XCTAssertEqual(meetings[0].location, "Rum Göteborg")
        XCTAssertEqual(meetings[0].joinURL?.host(), "teams.microsoft.com")
        XCTAssertEqual(meetings.map(\.isAnswered), [true, false])
        XCTAssertEqual(meetings[1].title, "(Utan titel)")
        XCTAssertNil(meetings[1].location)
        XCTAssertEqual(meetings[1].joinURL?.absoluteString, "https://us02web.zoom.us/j/123?pwd=abc")
    }

    func testGraphMeetingsAnsweredOrYourOwn() throws {
        func isAnswered(_ fields: String) throws -> Bool {
            let json = #"{"value":[{"id":"a","start":{"dateTime":"2026-11-27T13:00:00"},"end":{"dateTime":"2026-11-27T14:00:00"},\#(fields)}]}"#
            return try XCTUnwrap(Graph.meetings(from: Data(json.utf8)).first).isAnswered
        }
        XCTAssertTrue(try isAnswered(#""responseStatus":{"response":"tentativelyAccepted"}"#))
        XCTAssertTrue(try isAnswered(#""isOrganizer":true,"responseStatus":{"response":"none"}"#))
        XCTAssertFalse(try isAnswered(#""isOrganizer":false,"responseStatus":{"response":"notResponded"}"#))
        XCTAssertFalse(try isAnswered(#""isOrganizer":false,"responseStatus":{"response":"none"}"#))
    }

    func testMovedGraphMeetingGetsANewCountdown() throws {
        func sprint(at time: String) throws -> Meeting {
            let json = """
            {"value":[{"id":"a","subject":"Sprint","showAs":"busy","start":{"dateTime":"2026-11-27T\(time):00","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T15:00:00","timeZone":"UTC"}}]}
            """
            return try XCTUnwrap(Graph.meetings(from: Data(json.utf8)).first)
        }
        let original = try sprint(at: "13:00")
        let moved = try sprint(at: "13:15")
        func shown(_ meeting: Meeting) -> Meeting? {
            Countdown.meetingToShow([meeting], now: meeting.start.addingTimeInterval(-30), dismissed: [original.id]) { _ in 60 }
        }
        XCTAssertEqual(try sprint(at: "13:00").id, original.id)   // unmoved: stays dismissed across refreshes
        XCTAssertNil(shown(original))
        XCTAssertEqual(shown(moved), moved)
    }

    func testOAuthHelpers() {
        let payload = Graph.base64URL(Data(#"{"preferred_username":"anna@example.com","n":"åäö?"}"#.utf8))
        XCTAssertEqual(Graph.username(fromIDToken: "header.\(payload).signature"), "anna@example.com")
        XCTAssertNil(Graph.username(fromIDToken: "garbage"))

        XCTAssertEqual(Graph.tenantPath(""), "organizations")
        XCTAssertEqual(Graph.tenantPath(" contoso.onmicrosoft.com "), "contoso.onmicrosoft.com")
        XCTAssertNil(Graph.tenantPath("contoso/../common"))
        XCTAssertNotNil(Graph.clientID("00000000-1111-2222-3333-444444444444"))
        XCTAssertNil(Graph.clientID("not-a-guid"))

        XCTAssertEqual(Graph.formEncoded(["code": "a+b/c=d&e f"]), "code=a%2Bb%2Fc%3Dd%26e%20f")
        XCTAssertEqual(Graph.randomToken().count, 43)
        XCTAssertEqual(Graph.firstLine("AADSTS50194: Not multi-tenant.\r\nTrace ID: 1"), "AADSTS50194: Not multi-tenant.")
    }
}

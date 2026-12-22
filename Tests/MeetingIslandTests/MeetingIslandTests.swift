import XCTest
@testable import MeetingIsland

final class MeetingIslandTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func meeting(_ id: String, startsIn seconds: TimeInterval, minutes: Double = 30) -> Meeting {
        let start = now.addingTimeInterval(seconds)
        return Meeting(id: id, title: id, start: start, end: start.addingTimeInterval(minutes * 60), location: nil, joinURL: nil)
    }

    private func shown(_ meetings: [Meeting], dismissed: Set<String> = []) -> String? {
        Countdown.meetingToShow(meetings, now: now, lead: 60, dismissed: dismissed)?.id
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

    func testGraphCalendarViewParsing() throws {
        let json = """
        {"value":[
          {"id":"a","subject":"Sprint","start":{"dateTime":"2026-11-27T13:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T13:30:00.0000000","timeZone":"UTC"},"isAllDay":false,"isCancelled":false,"responseStatus":{"response":"accepted"},"location":{"displayName":"Rum Göteborg"},"onlineMeeting":{"joinUrl":"https://teams.microsoft.com/l/meetup-join/abc"}},
          {"id":"b","subject":"Inställt","start":{"dateTime":"2026-11-27T14:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T14:30:00.0000000","timeZone":"UTC"},"isCancelled":true},
          {"id":"c","subject":"Nej tack","start":{"dateTime":"2026-11-27T15:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T15:30:00.0000000","timeZone":"UTC"},"responseStatus":{"response":"declined"}},
          {"id":"d","subject":"Semester","start":{"dateTime":"2026-11-27T00:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-28T00:00:00.0000000","timeZone":"UTC"},"isAllDay":true},
          {"id":"e","subject":null,"start":{"dateTime":"2026-11-27T16:00:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2026-11-27T16:15:00.0000000","timeZone":"UTC"},"location":{"displayName":""},"onlineMeeting":null,"body":{"contentType":"text","content":"Hej!\\r\\nJoin Zoom Meeting\\r\\nhttps://us02web.zoom.us/j/123?pwd=abc\\r\\n"}},
          {"id":"f","subject":"Okänd zon","start":{"dateTime":"2026-11-27T17:00:00.0000000","timeZone":"W. Europe Standard Time"},"end":{"dateTime":"2026-11-27T17:30:00.0000000","timeZone":"W. Europe Standard Time"}}
        ]}
        """
        let meetings = try Graph.meetings(from: Data(json.utf8))
        XCTAssertEqual(meetings.map(\.id), ["a", "e"])
        XCTAssertEqual(meetings[0].start, ISO8601DateFormatter().date(from: "2026-11-27T13:00:00Z"))
        XCTAssertEqual(meetings[0].end, ISO8601DateFormatter().date(from: "2026-11-27T13:30:00Z"))
        XCTAssertEqual(meetings[0].location, "Rum Göteborg")
        XCTAssertEqual(meetings[0].joinURL?.host(), "teams.microsoft.com")
        XCTAssertEqual(meetings[1].title, "(Utan titel)")
        XCTAssertNil(meetings[1].location)
        XCTAssertEqual(meetings[1].joinURL?.absoluteString, "https://us02web.zoom.us/j/123?pwd=abc")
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

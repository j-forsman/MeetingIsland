import Foundation

/// One calendar occurrence that can get a countdown. Both sources drop all-day,
/// cancelled and declined events, and time marked as free, before building these.
struct Meeting: Equatable, Identifiable, Sendable {
    /// Unique per occurrence and start time, which both sources append: EventKit
    /// gives every occurrence of a recurring event the same identifier, and
    /// Graph keeps an event's when it is moved.
    let id: String
    let title: String
    let start: Date
    let end: Date
    let location: String?
    let joinURL: URL?
    /// Accepted, tentative or your own, not an invite you haven't answered.
    var isAnswered = false

    /// Has a place, with or without a meeting link: somewhere to walk to, so it
    /// gets a longer lead. Outlook puts "Microsoft Teams-möte" in the location,
    /// alone or as "Rum 3; Microsoft Teams-möte"; that and links aren't places.
    // ponytail: any other text counts ("Telefon" too); add names here if they turn up.
    var isInPerson: Bool {
        (location ?? "").lowercased().split(separator: /;|,\s|\n/).contains { part in
            let part = part.trimmingCharacters(in: .whitespaces)
            return !part.isEmpty && !part.contains("://") && !part.contains("microsoft teams")
                && !["teams", "teams-möte", "teams meeting", "online"].contains(part)
        }
    }
}

enum Countdown {
    /// How long the island stays up after the start, showing "NU".
    // ponytail: fixed; make it a setting if five minutes turns out wrong.
    static let linger: TimeInterval = 5 * 60

    /// Joining this close to the start (or later) means you are in the meeting,
    /// so its countdown goes away. Earlier than that it still gets one.
    static let joinedWindow: TimeInterval = 15 * 60

    /// The meeting to show at `now`: starting within its `lead` seconds or
    /// started less than `linger` ago, not over and not dismissed. When several
    /// qualify the start nearest `now` wins: a long lead can't hide a meeting
    /// that starts sooner or has just begun, and the next meeting still takes
    /// over from one that is lingering. For the same start an answered
    /// one wins, so an unanswered invite can't take a real meeting's place, then
    /// the longer lead (it is already on screen when the other one qualifies),
    /// then the id, so a refresh (EventKit returns events in no set order) can't swap the two.
    static func meetingToShow(_ meetings: [Meeting], now: Date, dismissed: Set<String>, lead: (Meeting) -> TimeInterval) -> Meeting? {
        meetings
            .filter { meeting in
                let untilStart = meeting.start.timeIntervalSince(now)
                return untilStart <= lead(meeting) && -untilStart < linger && now < meeting.end && !dismissed.contains(meeting.id)
            }
            .min { a, b in
                (abs(a.start.timeIntervalSince(now)), a.isAnswered ? 0 : 1, -lead(a), b.id)
                    < (abs(b.start.timeIntervalSince(now)), b.isAnswered ? 0 : 1, -lead(b), a.id)
            }
    }

    /// Other meetings that start at the same time as `meeting`, which the island
    /// can only mention. Same title and link means the same meeting in two
    /// calendars; with another link it can be an invite posing as the real one.
    static func clashes(with meeting: Meeting, in meetings: [Meeting], dismissed: Set<String>) -> [Meeting] {
        meetings
            .filter {
                $0.start == meeting.start && $0.id != meeting.id && !dismissed.contains($0.id)
                    && ($0.title != meeting.title || $0.joinURL != meeting.joinURL)
            }
            .sorted { $0.id > $1.id }
    }

    /// How loud the countdown is: blue, orange from 0:30, red from 0:15, the
    /// whole island flashing for 0:05–0:01, then "NU". Thresholds match the
    /// digits shown, which round up (0:30 is anything from 29.01 to 30 s).
    enum Stage: Equatable {
        case calm, soon, urgent, alarm, started
    }

    static func stage(secondsLeft: TimeInterval) -> Stage {
        switch secondsLeft {
        case ...0: .started
        case ...5: .alarm
        case ...15: .urgent
        case ...30: .soon
        default: .calm
        }
    }

    /// Chaos mode's chimes: the digit shown when one is due (10, 7, 4 and 1
    /// seconds left), else nil.
    static func chime(secondsLeft: TimeInterval) -> Int? {
        guard secondsLeft > 0, secondsLeft <= 10 else { return nil }
        let shown = Int(secondsLeft.rounded(.up))
        return [10, 7, 4, 1].contains(shown) ? shown : nil
    }

    /// "1:00", "0:42", "0:01"; nil from the start on.
    static func text(secondsLeft: TimeInterval) -> String? {
        guard secondsLeft > 0 else { return nil }
        let seconds = Int(secondsLeft.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Finds a video-meeting link in event text. Calendar text is written by
/// whoever sent the invite, so only https links to known meeting services are
/// ever used, never an arbitrary URL from the body.
enum JoinLink {
    static let hosts = [
        "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft",
        "zoom.us", "meet.google.com", "webex.com", "whereby.com"
    ]

    /// What a join link's path starts with, for services that also have pages an
    /// invite shouldn't get to open (Teams runs commands from links).
    // ponytail: Webex and Whereby take any path; their join links have no fixed
    // form, and a missed link is worse than a page on their own site. Links that
    // carry another address are rejected, since they may redirect to it.
    private static let teamsPaths = ["/l/meetup-join/", "/meet/", "/convene/", "/event/", "/registration/"]
    private static let zoomPaths = ["/j/", "/w/", "/s/", "/my/", "/wc/", "/ej/", "/ejl/", "/meeting/register/", "/webinar/register/"]

    static func find(in texts: [String?]) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts.compactMap({ $0 }) {
            // Plain-text invites write links as `text<href>`. When the text is
            // itself a URL (newer Teams invites: "Anslut till: https://…/meet/…?p=…")
            // the detector would run on into the href, so split at the brackets.
            let text = text.replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "<", with: " ")
                .replacingOccurrences(of: ">", with: " ")
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let url = match.url.map(unwrappingSafeLinks), isMeeting(url) { return url }
            }
        }
        return nil
    }

    /// Which of `hosts` a link goes to: that host itself or one under it.
    static func service(of url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        return hosts.first { host == $0 || host.hasSuffix("." + $0) }
    }

    static func isMeeting(_ url: URL) -> Bool {
        // An escaped host, a user name or a port is never in a real join link,
        // but can make the browser read the address differently than we do.
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), !host.contains("%"),
              url.user() == nil, url.password() == nil, [nil, 443].contains(url.port),
              let service = service(of: url)
        else { return false }
        guard let path = fullyDecoded(url.path(percentEncoded: true))?.lowercased(), !path.contains("..") else { return false }
        if service.hasPrefix("teams.") { return teamsPaths.contains(where: path.hasPrefix) }
        if service == "zoom.us" { return zoomPaths.contains(where: path.hasPrefix) }
        if service == "meet.google.com" {
            return path.hasPrefix("/lookup/") || path.wholeMatch(of: /\/[a-z]{3}-?[a-z]{4}-?[a-z]{3}\/?/) != nil
        }
        guard let query = fullyDecoded(url.query(percentEncoded: true) ?? "") else { return false }
        return ![path, query].contains { $0.contains("//") || $0.contains("\\") }
    }

    /// Decodes until nothing changes, so `%252e` can't hide a dot from us that
    /// the receiving app then finds. Nil when that can't be done: an escape that
    /// isn't UTF-8 (`%ff`) would leave the rest unread, and real links are never
    /// encoded more than a few times over.
    private static func fullyDecoded(_ text: String) -> String? {
        var text = text
        for _ in 0..<5 {
            guard let decoded = text.removingPercentEncoding else { return nil }
            if decoded == text { return text }
            text = decoded
        }
        return nil
    }

    /// The same Teams meeting as an `msteams:` link, which opens the app without
    /// the browser's "Open Teams?" page; nil for anything else. The form is the
    /// one that page itself hands to the Mac app. Only the two meeting paths
    /// qualify (isMeeting rejects `..`): other `msteams:` links run commands in Teams.
    static func teamsAppURL(_ url: URL) -> URL? {
        guard isMeeting(url), url.host()?.lowercased() == "teams.microsoft.com",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["/meet/", "/l/meetup-join/"].contains(where: parts.path.hasPrefix)
        else { return nil }
        return URL(string: "msteams:" + parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? ""))
    }

    /// Defender Safe Links wraps links as `…safelinks.protection.outlook.com/?url=<original>`.
    static func unwrappingSafeLinks(_ url: URL) -> URL {
        guard url.host()?.lowercased().hasSuffix(".safelinks.protection.outlook.com") == true,
              let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value,
              let innerURL = URL(string: inner)
        else { return url }
        return innerURL
    }
}

enum Format {
    /// "14:00" today, "28 nov. 2026 09:00" otherwise (in the app's language).
    static func when(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(
            date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened,
            locale: Language.current.locale
        ))
    }

    /// A meeting's row in the menu: "14:00  Sprint", "Pågår till 14:30  Sprint".
    static func menuTitle(_ meeting: Meeting, now: Date) -> String {
        let time = meeting.start > now ? when(meeting.start) : L("Pågår till \(when(meeting.end))", "Until \(when(meeting.end))")
        return "\(time)  \(shortened(meeting.title, to: 50))"
    }

    static func shortened(_ text: String, to length: Int) -> String {
        text.count > length ? String(text.prefix(length - 1)) + "…" : text
    }
}

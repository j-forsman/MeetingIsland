import Foundation

/// One calendar occurrence that can get a countdown. Both sources drop all-day,
/// cancelled and declined events before building these.
struct Meeting: Equatable, Identifiable, Sendable {
    /// Unique per occurrence: EventKit gives every occurrence of a recurring
    /// event the same identifier, so EventKitSource appends the start time.
    let id: String
    let title: String
    let start: Date
    let end: Date
    let location: String?
    let joinURL: URL?
}

enum Countdown {
    /// How long the island stays up after the start, showing "NU".
    // ponytail: fixed; make it a setting if five minutes turns out wrong.
    static let linger: TimeInterval = 5 * 60

    /// The meeting to show at `now`: starting within `lead` seconds or started
    /// less than `linger` ago, not over and not dismissed. When several qualify
    /// the latest start wins, so the next meeting takes over from one that is
    /// still lingering. Ties go by id, so a refresh (EventKit returns events in
    /// no set order) can't swap two meetings that start at the same time.
    static func meetingToShow(_ meetings: [Meeting], now: Date, lead: TimeInterval, dismissed: Set<String>) -> Meeting? {
        meetings
            .filter { meeting in
                let untilStart = meeting.start.timeIntervalSince(now)
                return untilStart <= lead && -untilStart < linger && now < meeting.end && !dismissed.contains(meeting.id)
            }
            .max { ($0.start, $0.id) < ($1.start, $1.id) }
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

    static func isMeeting(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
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
    /// "14:00" today, "28 nov. 2026 09:00" otherwise (in the system's locale).
    static func when(_ date: Date) -> String {
        date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
    }
}

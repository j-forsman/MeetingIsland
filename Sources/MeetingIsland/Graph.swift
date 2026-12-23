import CryptoKit
import Foundation
import Security

/// Microsoft Graph as a calendar source: OAuth 2.0 authorization code + PKCE
/// against Entra ID as a public client (no secret), then `/me/calendarView`.
/// These are the app's only network calls: login.microsoftonline.com and
/// graph.microsoft.com. The refresh token lives in the login Keychain.
@MainActor
final class GraphClient {
    static let callbackScheme = "meetingisland"
    static let redirectURI = "meetingisland://auth"
    private static let scopes = "openid profile offline_access Calendars.Read"

    private(set) var isSignedIn = false
    private var refreshToken: String? { didSet { isSignedIn = refreshToken != nil } }
    private var accessToken: String?
    private var accessTokenExpiry = Date.distantPast
    private var pendingSignIn: (verifier: String, state: String)?
    /// Bumped by signOut(), so a response that was in flight then can't write
    /// the session back.
    private var generation = 0
    /// Keeps nothing on disk. URLSession.shared can cache a reply there together
    /// with its access token.
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Reads the stored refresh token. Not done in init, so `--render` never
    /// touches the Keychain (an unsigned build would get a password prompt).
    func load() {
        refreshToken = Keychain.read()
        // What versions that used URLSession.shared may have left on disk.
        URLCache.shared.removeAllCachedResponses()
    }

    func signOut() {
        generation += 1
        refreshToken = nil
        accessToken = nil
        accessTokenExpiry = .distantPast
        Keychain.delete()
    }

    /// The Entra sign-in page to open in a web authentication session; nil when
    /// the client or tenant ID isn't valid.
    func signInURL(clientID: String, tenant: String) -> URL? {
        guard let clientID = Graph.clientID(clientID), let tenant = Graph.tenantPath(tenant) else { return nil }
        let verifier = Graph.randomToken()
        let state = Graph.randomToken()
        pendingSignIn = (verifier, state)
        var components = URLComponents(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "response_mode", value: "query"),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Graph.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "prompt", value: "select_account")
        ]
        return components?.url
    }

    /// Exchanges the code in the sign-in callback for tokens. Returns the
    /// account name from the ID token, for display.
    func completeSignIn(callback: URL, clientID: String, tenant: String) async throws -> String? {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        guard let pending = pendingSignIn, value("state") == pending.state else {
            throw GraphError(L("Inloggningssvaret hörde inte till den här inloggningen. Försök igen.", "The sign-in response didn't belong to this sign-in. Try again."))
        }
        pendingSignIn = nil
        if let error = value("error") {
            throw GraphError(Graph.firstLine(value("error_description")?.replacingOccurrences(of: "+", with: " ") ?? error))
        }
        guard let code = value("code"), let clientID = Graph.clientID(clientID), let tenant = Graph.tenantPath(tenant) else {
            throw GraphError(L("Microsoft skickade ingen inloggningskod.", "Microsoft didn't send a sign-in code."))
        }
        let tokens = try await requestTokens([
            "client_id": clientID,
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Self.redirectURI,
            "code_verifier": pending.verifier,
            "scope": Self.scopes
        ], tenant: tenant)
        guard tokens.refreshToken != nil else {
            throw GraphError(L("Microsoft gav ingen refresh-token (saknas offline_access?).", "Microsoft didn't return a refresh token (is offline_access missing?)."))
        }
        return tokens.idToken.flatMap(Graph.username(fromIDToken:))
    }

    /// Meetings overlapping `start...end` in the signed-in user's default calendar.
    func meetings(from start: Date, to end: Date, clientID: String, tenant: String) async throws -> [Meeting] {
        guard let clientID = Graph.clientID(clientID), let tenant = Graph.tenantPath(tenant) else {
            throw GraphError(L("Ogiltigt client- eller tenant-ID.", "Invalid client or tenant ID."))
        }
        let iso = ISO8601DateFormatter()
        var components = URLComponents(string: "https://graph.microsoft.com/v1.0/me/calendarView")
        components?.queryItems = [
            URLQueryItem(name: "startDateTime", value: iso.string(from: start)),
            URLQueryItem(name: "endDateTime", value: iso.string(from: end)),
            URLQueryItem(name: "$select", value: "subject,start,end,isAllDay,isCancelled,isOrganizer,responseStatus,showAs,location,onlineMeeting,body"),
            URLQueryItem(name: "$orderby", value: "start/dateTime"),
            // calendarView's maximum; a 12 h window never comes near it, so no paging.
            URLQueryItem(name: "$top", value: "1000")
        ]
        guard let url = components?.url else { throw GraphError(L("Kunde inte bygga Graph-anropet.", "Couldn't build the Graph request.")) }

        for attempt in 0..<2 {
            let started = generation
            let token = try await validAccessToken(clientID: clientID, tenant: tenant)
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            // Plain-text bodies, for join links that are only in the invite text.
            // (No outlook.timezone: without it times come back in UTC.)
            request.setValue("outlook.body-content-type=\"text\"", forHTTPHeaderField: "Prefer")
            let (data, response) = try await session.data(for: request)
            guard started == generation else { throw CancellationError() }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, attempt == 0 {
                accessToken = nil   // revoked or expired early: refresh once and retry
                continue
            }
            guard status == 200 else {
                throw GraphError(Graph.errorMessage(data) ?? L("Graph svarade med HTTP \(status).", "Graph responded with HTTP \(status)."))
            }
            return try Graph.meetings(from: data)
        }
        throw GraphError(L("Graph nekade åtkomst.", "Graph denied access."))
    }

    private func validAccessToken(clientID: String, tenant: String) async throws -> String {
        if let accessToken, Date() < accessTokenExpiry { return accessToken }
        guard let refreshToken else { throw GraphError(L("Inte inloggad.", "Not signed in.")) }
        return try await requestTokens([
            "client_id": clientID,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "scope": Self.scopes
        ], tenant: tenant).accessToken
    }

    private func requestTokens(_ form: [String: String], tenant: String) async throws -> TokenResponse {
        guard let url = URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token") else {
            throw GraphError(L("Ogiltigt tenant-ID.", "Invalid tenant ID."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Graph.formEncoded(form).utf8)
        let started = generation
        let (data, response) = try await session.data(for: request)
        guard started == generation else { throw CancellationError() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let error = try? JSONDecoder.snakeCase.decode(OAuthError.self, from: data)
            // A revoked or expired refresh token, or one that needs a new MFA
            // prompt, never recovers on its own: the user has to sign in again.
            if form["grant_type"] == "refresh_token", ["invalid_grant", "interaction_required"].contains(error?.error) {
                signOut()
            }
            throw GraphError(Graph.firstLine(error?.errorDescription ?? error?.error ?? L("Inloggningen misslyckades.", "Sign-in failed.")))
        }
        let tokens = try JSONDecoder.snakeCase.decode(TokenResponse.self, from: data)
        accessToken = tokens.accessToken
        accessTokenExpiry = Date().addingTimeInterval(TimeInterval(tokens.expiresIn ?? 3600) - 120)
        if let newRefreshToken = tokens.refreshToken {   // Entra hands out a new one on every use
            refreshToken = newRefreshToken
            Keychain.save(newRefreshToken)
        }
        return tokens
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int?
        let idToken: String?
    }

    private struct OAuthError: Decodable {
        let error: String?
        let errorDescription: String?
    }
}

struct GraphError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Pure helpers for GraphClient: parsing and OAuth plumbing, kept free of
/// state so they can be tested.
enum Graph {
    private struct Events: Decodable { let value: [Event] }
    private struct Event: Decodable {
        let id: String
        let subject: String?
        let start: DateTimeZone
        let end: DateTimeZone
        let isAllDay: Bool?
        let isCancelled: Bool?
        let isOrganizer: Bool?
        let responseStatus: ResponseStatus?
        let showAs: String?
        let location: Location?
        let onlineMeeting: OnlineMeeting?
        let body: Body?
    }
    private struct DateTimeZone: Decodable { let dateTime: String; let timeZone: String? }
    private struct ResponseStatus: Decodable { let response: String? }
    private struct Location: Decodable { let displayName: String? }
    private struct OnlineMeeting: Decodable { let joinUrl: String? }
    private struct Body: Decodable { let content: String? }
    private struct ErrorBody: Decodable {
        struct Inner: Decodable { let message: String? }
        let error: Inner?
    }

    /// A `/calendarView` response as meetings, without all-day, cancelled and
    /// declined events and time marked as free. Graph keeps an event's id when
    /// it is moved, so the start time is part of ours: a meeting that was
    /// dismissed or joined and then moved gets a new countdown.
    static func meetings(from data: Data) throws -> [Meeting] {
        try JSONDecoder().decode(Events.self, from: data).value.compactMap { event in
            guard event.isAllDay != true, event.isCancelled != true, event.responseStatus?.response != "declined",
                  event.showAs != "free",
                  let start = date(event.start), let end = date(event.end)
            else { return nil }
            let title = (event.subject ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let location = event.location?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Meeting(
                id: "\(event.id)|\(start.timeIntervalSince1970)",
                title: title.isEmpty ? L("(Utan titel)", "(No title)") : title,
                start: start,
                end: end,
                location: location?.isEmpty == false ? location : nil,
                joinURL: JoinLink.find(in: [event.onlineMeeting?.joinUrl, location, event.body?.content]),
                isAnswered: event.isOrganizer == true || ["accepted", "tentativelyAccepted", "organizer"].contains(event.responseStatus?.response)
            )
        }
    }

    /// Graph dates look like `2026-11-27T13:00:00.0000000` plus a separate zone
    /// name, "UTC" unless asked otherwise. A zone Foundation doesn't know (a
    /// Windows name) drops the event rather than guessing its time wrong.
    private static func date(_ value: DateTimeZone) -> Date? {
        guard let zone = TimeZone(identifier: value.timeZone ?? "UTC") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.timeZone = zone
        return formatter.date(from: String(value.dateTime.prefix(19)))
    }

    static func errorMessage(_ data: Data) -> String? {
        (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error?.message
    }

    /// `preferred_username` from an ID token's payload. Display only, so the
    /// signature isn't checked; the token came straight from Entra over TLS.
    static func username(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return claims["preferred_username"] as? String ?? claims["email"] as? String
    }

    /// The trimmed client ID if it is a GUID, as Entra application IDs are.
    static func clientID(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return UUID(uuidString: trimmed) == nil ? nil : trimmed
    }

    /// The tenant as a URL path segment: a GUID or domain, `organizations` when
    /// empty, nil when it contains anything else.
    static func tenantPath(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "organizations" }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-")
        return trimmed.unicodeScalars.allSatisfy(allowed.contains) ? trimmed : nil
    }

    static func formEncoded(_ form: [String: String]) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return form
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")" }
            .joined(separator: "&")
    }

    /// 32 random bytes, base64url: a PKCE verifier or an OAuth state.
    static func randomToken() -> String {
        base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Entra error descriptions end in Trace/Correlation IDs on later lines.
    static func firstLine(_ text: String) -> String {
        let line = text.components(separatedBy: .newlines).first ?? text
        return String(line.trimmingCharacters(in: .whitespaces).prefix(300))
    }
}

/// The Graph refresh token, as one generic password in the login Keychain.
enum Keychain {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.j-forsman.MeetingIsland",
            kSecAttrAccount as String: "graph-refresh-token"
        ]
    }

    static func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String) {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

extension JSONDecoder {
    static var snakeCase: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

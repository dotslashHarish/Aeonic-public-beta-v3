import CryptoKit
import Foundation

/// Google OAuth 2.0 for an installed app, as Google and RFC 8252 describe it: Google's own page in the system browser, a one-time
/// code with PKCE, and no client secret. Aeonic never sees your Google password. Needs only a client ID, no Firebase.
enum GoogleOAuth {
    /// Aeonic can only see the files it made itself, nothing else in your Drive.
    static let driveScope = "https://www.googleapis.com/auth/drive.file"
    nonisolated(unsafe) static var session = URLSession(configuration: .ephemeral)

    /// "1234-abc.apps.googleusercontent.com", or nil when it's something else, such as a client secret.
    static func clientId(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.range(of: #"^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil ? t : nil
    }
    static func scheme(_ clientId: String) -> String { "com.googleusercontent.apps." + clientId.replacingOccurrences(of: ".apps.googleusercontent.com", with: "") }

    /// One try at signing in.
    struct Attempt {
        let clientId: String
        let verifier = random(), state = random()
        var redirect: String { scheme(clientId) + ":/oauth2redirect" }
        var url: URL {
            var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            c.queryItems = [.init(name: "client_id", value: clientId), .init(name: "redirect_uri", value: redirect), .init(name: "response_type", value: "code"),
                            .init(name: "scope", value: "openid email " + driveScope), .init(name: "state", value: state),
                            .init(name: "code_challenge", value: encoded(Data(SHA256.hash(data: Data(verifier.utf8))))),
                            .init(name: "code_challenge_method", value: "S256"), .init(name: "prompt", value: "consent select_account")]
            return c.url!
        }
        /// The one-time code Google sent back, once it's certain the answer belongs to this try.
        func code(_ back: URL) throws -> String {
            let q = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func v(_ n: String) -> String? { q.first { $0.name == n }?.value }
            guard v("state") == state else { throw APIError(message: "That sign-in didn't start in Aeonic. Try again.") }
            if v("error") == "access_denied" { throw APIError(message: "You didn't allow access, so nothing was connected.") }
            guard let code = v("code") else { throw APIError(message: "Google didn't sign you in\(v("error").map { ": \($0)" } ?? ".")") }
            return code
        }
    }
    struct Tokens { var access: String; var until: Date; var refresh: String?; var email: String? }

    static func tokens(_ a: Attempt, code: String) async throws -> Tokens {
        let j = try await token(["grant_type": "authorization_code", "client_id": a.clientId, "code": code, "code_verifier": a.verifier, "redirect_uri": a.redirect])
        guard (j["scope"] as? String ?? "").split(separator: " ").contains(Substring(driveScope)) else {
            throw APIError(message: "Tick the box for Google Drive on Google's page, so Aeonic can save its backup there.")
        }
        guard let t = read(j), t.refresh != nil else { throw APIError(message: "Google didn't sign you in.") }
        return t
    }
    static func refresh(_ token: String, clientId: String) async throws -> Tokens {
        guard let t = read(try await self.token(["grant_type": "refresh_token", "client_id": clientId, "refresh_token": token])) else { throw SignInAgain() }
        return t
    }
    /// Google forgets that Aeonic was allowed in.
    static func revoke(_ token: String) async { _ = try? await send(form("https://oauth2.googleapis.com/revoke", ["token": token])) }

    struct SignInAgain: LocalizedError { var errorDescription: String? { "Google ended the connection. Sign in again." } }

    private static func token(_ f: [String: String]) async throws -> [String: Any] {
        let (d, code) = try await send(form("https://oauth2.googleapis.com/token", f))
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard code < 300 else {
            if j["error"] as? String == "invalid_grant" { throw SignInAgain() }
            if j["error"] as? String == "invalid_client" { throw APIError(message: "Google doesn't know that client ID. Check it, and that it's of the type iOS.") }
            throw APIError(message: "Google: \(j["error_description"] as? String ?? "error \(code)")")
        }
        return j
    }
    private static func read(_ j: [String: Any]) -> Tokens? {
        guard let a = j["access_token"] as? String else { return nil }
        return Tokens(access: a, until: Date().addingTimeInterval((j["expires_in"] as? Double ?? 3600) - 60), refresh: j["refresh_token"] as? String,
                      email: (j["id_token"] as? String).flatMap(email))
    }
    /// The address in Google's ID token, only to show who's signed in. It came straight from Google over HTTPS.
    static func email(_ idToken: String) -> String? {
        let p = idToken.split(separator: ".")
        guard p.count == 3 else { return nil }
        var b = p[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["email"] as? String
    }
    private static func random() -> String { encoded(Data((0..<32).map { _ in UInt8.random(in: 0...255) })) }
    private static func encoded(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    private static func form(_ url: String, _ f: [String: String]) -> URLRequest {
        var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
        var r = URLRequest(url: URL(string: url)!); r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(f.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }.joined(separator: "&").utf8)
        return r
    }
    static func send(_ r: URLRequest) async throws -> (Data, Int) {
        do { let (d, a) = try await session.data(for: r); return (d, (a as? HTTPURLResponse)?.statusCode ?? 0) }
        catch { throw APIError(message: "Couldn't reach Google. Check your internet connection.") }
    }
}

/// The one file Aeonic keeps in your Google Drive: the same encrypted backup as in iCloud Drive.
struct DriveFile {
    let access: String
    static let name = "Aeonic backup.json"
    private static let files = "https://www.googleapis.com/drive/v3/files"

    struct Found { let id: String; let modified: Date? }
    func find() async throws -> Found? {
        var c = URLComponents(string: Self.files)!
        c.queryItems = [.init(name: "q", value: "name = '\(Self.name)' and trashed = false"), .init(name: "orderBy", value: "modifiedTime desc"),
                        .init(name: "pageSize", value: "1"), .init(name: "fields", value: "files(id,modifiedTime)")]
        let j = try JSONSerialization.jsonObject(with: try await ask(URLRequest(url: c.url!))) as? [String: Any]
        guard let f = (j?["files"] as? [[String: Any]])?.first, let id = f["id"] as? String else { return nil }
        let df = ISO8601DateFormatter(); df.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return Found(id: id, modified: (f["modifiedTime"] as? String).flatMap(df.date))
    }
    func load(_ id: String) async throws -> Data { try await ask(URLRequest(url: URL(string: "\(Self.files)/\(id)?alt=media")!)) }

    /// Replaces the file, or makes it the first time.
    func save(_ data: Data) async throws {
        let upload = "https://www.googleapis.com/upload/drive/v3/files"
        var r: URLRequest
        if let f = try await find() {
            r = URLRequest(url: URL(string: "\(upload)/\(f.id)?uploadType=media")!); r.httpMethod = "PATCH"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = data
        } else {
            let edge = "aeonic-\(UUID().uuidString)"
            r = URLRequest(url: URL(string: "\(upload)?uploadType=multipart")!); r.httpMethod = "POST"
            r.setValue("multipart/related; boundary=\(edge)", forHTTPHeaderField: "Content-Type")
            var b = Data("--\(edge)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{\"name\":\"\(Self.name)\"}\r\n--\(edge)\r\nContent-Type: application/json\r\n\r\n".utf8)
            b.append(data); b.append(Data("\r\n--\(edge)--".utf8))
            r.httpBody = b
        }
        _ = try await ask(r)
    }

    private func ask(_ request: URLRequest) async throws -> Data {
        var r = request
        r.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let (d, code) = try await GoogleOAuth.send(r)
        guard code >= 300 || code == 0 else { return d }
        let text = String(decoding: d, as: UTF8.self)
        if code == 401 { throw GoogleOAuth.SignInAgain() }
        if text.contains("accessNotConfigured") || text.contains("SERVICE_DISABLED") { throw APIError(message: "Turn on the Google Drive API in your Google Cloud project first (step 2).") }
        if text.contains("storageQuotaExceeded") { throw APIError(message: "Your Google Drive is full.") }
        throw APIError(message: "Google Drive answered with an error (\(code)).")
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Sends one HTTP request. URLSession in the app, a stub in tests.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: HTTPTransport {
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ICloudError.badResponse("not an HTTP response")
        }
        return (data, http)
    }

    /// A session that never stores or sends cookies by itself: the CookieJar
    /// is the only cookie store, so its contents are exactly what we persist.
    public static func iCloudSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }
}

/// Talks to the private iCloud web endpoints that www.icloud.com uses for
/// Hide My Email, with the session cookies captured at sign-in.
@MainActor
public final class ICloudClient {
    public static let webOrigin = "https://www.icloud.com"
    public static let validateURL = URL(string: "https://setup.icloud.com/setup/ws/1/validate")!
    static let accountLoginURL = URL(string: "https://setup.icloud.com/setup/ws/1/accountLogin")!

    /// Called whenever Apple rotates a cookie, so the caller can persist the jar.
    public var onJarChange: ((CookieJar) -> Void)?
    /// Called when `refreshSession` has replaced an ended session with a new one.
    public var onRenew: (() -> Void)?
    public private(set) var jar: CookieJar {
        didSet { if jar != oldValue { onJarChange?(jar) } }
    }
    public private(set) var account: Account?
    /// Lets `refreshSession` start a new session once Apple ends this one.
    public private(set) var renewal: RenewalToken?
    private var refreshing: Task<Account, Error>?
    public var web: WebClientInfo
    public let clientID: String
    private let transport: HTTPTransport

    public init(jar: CookieJar, account: Account? = nil, renewal: RenewalToken? = nil,
                web: WebClientInfo = .fallback,
                clientID: String = UUID().uuidString.uppercased(),
                transport: HTTPTransport = URLSession.iCloudSession()) {
        self.jar = jar
        self.account = account
        self.renewal = renewal
        self.web = web
        self.clientID = clientID
        self.transport = transport
    }

    /// Checks the session with Apple and reads the account details. Apple
    /// answers with fresh cookies, so calling this regularly keeps the session alive.
    @discardableResult
    public func validateSession() async throws -> Account {
        let (status, json) = try await send("POST", Self.validateURL, body: nil)
        guard status == 200, let json, json["dsInfo"] != nil else {
            throw Self.error(from: json, status: status)
        }
        let account = try Self.account(from: json)
        self.account = account
        return account
    }

    /// Checks the session and, if Apple has ended it, starts a new one with the
    /// renewal token. Throws `.signedOut` only when the user has to sign in again.
    /// Calls made while one is running share its result.
    @discardableResult
    public func refreshSession() async throws -> Account {
        if let refreshing { return try await refreshing.value }
        let task = Task {
            do {
                return try await validateSession()
            } catch ICloudError.signedOut where renewal != nil {
                return try await renewSession()
            }
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func renewSession() async throws -> Account {
        guard let renewal else { throw ICloudError.signedOut }
        // Unlike other calls this one works without cookies: they may all have expired.
        let (status, json) = try await send("POST", Self.accountLoginURL, body: renewal.loginBody,
                                            needsCookies: false)
        if status >= 500 || status == 408 || status == 429 { throw ICloudError.http(status: status) }
        // hsaChallengeRequired: Apple no longer trusts this browser and wants a 2FA code.
        guard status == 200, let json, json["dsInfo"] != nil,
              json["hsaChallengeRequired"] as? Bool != true
        else { throw ICloudError.signedOut }
        let account = try Self.account(from: json)
        self.account = account
        onRenew?()
        return account
    }

    /// Asks Apple for a new address and reserves it under `label`. Returns the address.
    public func createAddress(label: String, note: String) async throws -> String {
        guard let account else { throw ICloudError.signedOut }
        if account.hideMyEmailAvailable == false { throw ICloudError.unavailable }
        let base = account.mailServiceURL

        let generated = try await hme("POST", base.appendingPathComponent("v1/hme/generate"),
                                      body: ["langCode": web.langCode])
        guard let result = generated["result"] as? [String: Any],
              let address = result["hme"] as? String, !address.isEmpty
        else { throw ICloudError.badResponse("no address in generate response") }

        _ = try await hme("POST", base.appendingPathComponent("v1/hme/reserve"),
                          body: ["hme": address, "label": label, "note": note])
        return address
    }

    // MARK: - Requests

    private func hme(_ method: String, _ url: URL, body: [String: Any]) async throws -> [String: Any] {
        let (status, json) = try await send(method, url, body: body)
        guard status == 200, let json, json["success"] as? Bool == true else {
            throw Self.error(from: json, status: status)
        }
        return json
    }

    private func send(_ method: String, _ url: URL, body: [String: Any]?, needsCookies: Bool = true) async throws
        -> (status: Int, json: [String: Any]?)
    {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        var query = [
            URLQueryItem(name: "clientBuildNumber", value: web.buildNumber),
            URLQueryItem(name: "clientMasteringNumber", value: web.masteringNumber),
            URLQueryItem(name: "clientId", value: clientID),
        ]
        if let dsid = account?.dsid { query.append(URLQueryItem(name: "dsid", value: dsid)) }
        components.queryItems = query
        guard let requestURL = components.url else { throw ICloudError.badResponse("bad URL") }
        let cookie = jar.header(for: requestURL)
        if cookie == nil, needsCookies { throw ICloudError.signedOut }

        var request = URLRequest(url: requestURL)
        request.httpMethod = method
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(web.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.webOrigin, forHTTPHeaderField: "Origin")
        request.setValue(Self.webOrigin + "/", forHTTPHeaderField: "Referer")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, response) = try await transport.send(request)
        if renewal != nil, let token = response.value(forHTTPHeaderField: "X-Apple-Session-Token"), !token.isEmpty {
            renewal?.sessionToken = token
        }
        jar.absorb(response)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (response.statusCode, json)
    }

    // MARK: - Response parsing

    /// Maps an unsuccessful response to an error. Apple uses several shapes:
    /// `{"error":{"errorCode":"-41015","errorMessage":"…"}}`,
    /// `{"error":1,"reason":"…"}` and `{"success":false,"error":"…"}`.
    nonisolated static func error(from json: [String: Any]?, status: Int) -> ICloudError {
        var code: String?
        var message: String?
        if let detail = json?["error"] as? [String: Any] {
            code = (detail["errorCode"] ?? detail["code"]).map { "\($0)" }
            message = (detail["errorMessage"] ?? detail["message"]) as? String
        } else if let text = json?["error"] as? String {
            message = text
        }
        message = message ?? (json?["reason"] as? String) ?? (json?["errorMessage"] as? String)

        if code == "-41015" { return .rateLimited(message: message ?? "rate limited") }
        if [401, 421, 450].contains(status) { return .signedOut }
        // A server failure says nothing about the session, whatever its text mentions.
        if status >= 500 { return message.map { .apple(code: code, message: $0) } ?? .http(status: status) }
        let lower = message?.lowercased() ?? ""
        if lower.contains("session") || lower.contains("x-apple-webauth") { return .signedOut }
        if status != 200, message == nil { return .http(status: status) }
        return .apple(code: code, message: message ?? "unknown error")
    }

    nonisolated static func account(from json: [String: Any]) throws -> Account {
        guard let ds = json["dsInfo"] as? [String: Any], let dsid = ds["dsid"] else {
            throw ICloudError.badResponse("no dsInfo.dsid")
        }
        let services = json["webservices"] as? [String: Any] ?? [:]
        guard let mail = mailServiceURL(webservices: services, partition: json["userPartition"]) else {
            throw ICloudError.unavailable
        }
        let name = (ds["fullName"] as? String)
            ?? [ds["firstName"], ds["lastName"]].compactMap { $0 as? String }.joined(separator: " ")
        return Account(
            dsid: "\(dsid)",
            appleID: ds["appleId"] as? String,
            fullName: name.isEmpty ? nil : name,
            mailServiceURL: mail,
            hideMyEmailAvailable: ds["isHideMyEmailFeatureAvailable"] as? Bool,
            extendedLogin: json["isExtendedLogin"] as? Bool
        )
    }

    /// Where the account's Hide My Email service lives. Apple lists it under
    /// `webservices`; if it doesn't, build it from the account's partition number.
    nonisolated static func mailServiceURL(webservices: [String: Any], partition: Any?) -> URL? {
        func serviceURL(_ entry: Any?) -> URL? {
            guard let string = (entry as? [String: Any])?["url"] as? String,
                  let url = URL(string: string), url.host != nil else { return nil }
            return url
        }
        for key in ["premiummailsettings", "maildomainws"] {
            if let url = serviceURL(webservices[key]) { return url }
        }
        for entry in webservices.values {
            if let url = serviceURL(entry), url.host?.contains("maildomainws") == true { return url }
        }

        var number: String? = partition.map { "\($0)" }
        if number == nil {
            // Every service host carries the partition: "p68-contactsws.icloud.com".
            for entry in webservices.values {
                guard let host = serviceURL(entry)?.host,
                      let match = host.range(of: #"^p(\d+)-"#, options: .regularExpression)
                else { continue }
                number = String(host[match].dropFirst().dropLast())
                break
            }
        }
        guard let number, Int(number) != nil else { return nil }
        return URL(string: "https://p\(number)-maildomainws.icloud.com")
    }
}

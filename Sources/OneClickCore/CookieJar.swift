// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A cookie in a form that survives a round trip through JSON (for the Keychain).
public struct StoredCookie: Codable, Equatable, Sendable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expires: Date?
    public var secure: Bool
    public var httpOnly: Bool

    public init(name: String, value: String, domain: String, path: String = "/",
                expires: Date? = nil, secure: Bool = true, httpOnly: Bool = false) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expires = expires
        self.secure = secure
        self.httpOnly = httpOnly
    }

    public init(_ cookie: HTTPCookie) {
        self.init(name: cookie.name, value: cookie.value, domain: cookie.domain,
                  path: cookie.path, expires: cookie.expiresDate,
                  secure: cookie.isSecure, httpOnly: cookie.isHTTPOnly)
    }

    /// Converts back to an `HTTPCookie`, e.g. to seed a web view's cookie store.
    public var httpCookie: HTTPCookie? {
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: value, .domain: domain, .path: path,
        ]
        if let expires { props[.expires] = expires }
        if secure { props[.secure] = "TRUE" }
        if httpOnly { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        return HTTPCookie(properties: props)
    }

    /// A cookie whose domain starts with "." applies to that domain and its
    /// subdomains; one without the dot applies to that exact host only.
    func matches(host: String) -> Bool {
        let host = host.lowercased()
        let domain = self.domain.lowercased()
        if domain.hasPrefix(".") {
            return host == domain.dropFirst() || host.hasSuffix(domain)
        }
        return host == domain
    }

    func matches(path requestPath: String) -> Bool {
        if path == "/" || requestPath == path { return true }
        let prefix = path.hasSuffix("/") ? path : path + "/"
        return requestPath.hasPrefix(prefix)
    }

    func isExpired(at now: Date) -> Bool {
        if let expires { return expires <= now }
        return false
    }
}

/// Holds the iCloud web session: every cookie captured at sign-in, kept current
/// with the `Set-Cookie` headers Apple sends back on each API response.
public struct CookieJar: Codable, Equatable, Sendable {
    public private(set) var cookies: [StoredCookie] = []

    public init(_ cookies: [StoredCookie] = []) {
        for cookie in cookies { insert(cookie) }
    }

    public init(httpCookies: [HTTPCookie]) {
        self.init(httpCookies.map(StoredCookie.init))
    }

    /// Adds or replaces a cookie. An already-expired cookie is how a server
    /// deletes one, so it removes any stored cookie with the same identity.
    public mutating func insert(_ cookie: StoredCookie, now: Date = Date()) {
        cookies.removeAll {
            $0.name == cookie.name
                && $0.domain.lowercased() == cookie.domain.lowercased()
                && $0.path == cookie.path
        }
        if !cookie.isExpired(at: now) { cookies.append(cookie) }
    }

    /// Applies the response's `Set-Cookie` headers. Returns true if the jar changed.
    @discardableResult
    public mutating func absorb(_ response: HTTPURLResponse, now: Date = Date()) -> Bool {
        guard let url = response.url,
              let header = response.value(forHTTPHeaderField: "Set-Cookie")
        else { return false }
        let before = self
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: url) {
            insert(StoredCookie(cookie), now: now)
        }
        return before != self
    }

    /// The `Cookie` request header for a URL, or nil if no cookie applies.
    /// When two cookies share a name, the more specific one (longer domain,
    /// then longer path) is sent. Order is by specificity, then name.
    public func header(for url: URL, now: Date = Date()) -> String? {
        guard let host = url.host else { return nil }
        let path = url.path.isEmpty ? "/" : url.path
        let https = url.scheme?.lowercased() == "https"
        let applicable = cookies
            .filter { !$0.isExpired(at: now) && $0.matches(host: host) && $0.matches(path: path) }
            .filter { https || !$0.secure }
            .sorted {
                ($0.domain.count, $0.path.count, $1.name) > ($1.domain.count, $1.path.count, $0.name)
            }
        var seen = Set<String>()
        let pairs = applicable.compactMap { cookie -> String? in
            guard seen.insert(cookie.name).inserted else { return nil }
            return "\(cookie.name)=\(cookie.value)"
        }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    /// True if the jar has a live cookie with this name for `domain` or a parent of it.
    public func has(_ name: String, for host: String, now: Date = Date()) -> Bool {
        cookies.contains { $0.name == name && !$0.isExpired(at: now) && $0.matches(host: host) }
    }

    /// Whether the jar looks like a signed-in iCloud web session.
    public var hasICloudSession: Bool {
        has("X-APPLE-WEBAUTH-USER", for: "setup.icloud.com")
            && has("X-APPLE-WEBAUTH-TOKEN", for: "setup.icloud.com")
    }
}

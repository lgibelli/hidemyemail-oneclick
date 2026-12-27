// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The signed-in iCloud account, as reported by Apple's session check.
public struct Account: Codable, Equatable, Sendable {
    public var dsid: String
    public var appleID: String?
    public var fullName: String?
    /// Base URL of the account's mail-domain service, e.g. https://p68-maildomainws.icloud.com
    public var mailServiceURL: URL
    /// nil when Apple's response did not say.
    public var hideMyEmailAvailable: Bool?
    /// Whether Apple treats this as a "Keep me signed in" session. nil if it did not say.
    public var extendedLogin: Bool?

    public init(dsid: String, appleID: String? = nil, fullName: String? = nil,
                mailServiceURL: URL, hideMyEmailAvailable: Bool? = nil, extendedLogin: Bool? = nil) {
        self.dsid = dsid
        self.appleID = appleID
        self.fullName = fullName
        self.mailServiceURL = mailServiceURL
        self.hideMyEmailAvailable = hideMyEmailAvailable
        self.extendedLogin = extendedLogin
    }
}

/// How the iCloud web client identifies itself. Captured from the sign-in web
/// view when possible so the app's requests look like the page's own.
public struct WebClientInfo: Codable, Equatable, Sendable {
    public var userAgent: String
    public var buildNumber: String
    public var masteringNumber: String
    public var langCode: String

    public init(userAgent: String, buildNumber: String, masteringNumber: String, langCode: String = "en-us") {
        self.userAgent = userAgent
        self.buildNumber = buildNumber
        self.masteringNumber = masteringNumber
        self.langCode = langCode
    }

    public static let fallback = WebClientInfo(
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
        buildNumber: "2626Build17",
        masteringNumber: "2626Build17"
    )

    /// Finds the build numbers the iCloud web app sent, in the URLs of requests
    /// it made (from the page's resource timing entries).
    public func updated(fromRequestURLs urls: [String]) -> WebClientInfo {
        var info = self
        for string in urls {
            guard let items = URLComponents(string: string)?.queryItems else { continue }
            let build = items.first { $0.name == "clientBuildNumber" }?.value
            let mastering = items.first { $0.name == "clientMasteringNumber" }?.value
            if let build, !build.isEmpty {
                info.buildNumber = build
                info.masteringNumber = (mastering?.isEmpty == false) ? mastering! : build
                break
            }
        }
        return info
    }
}

public enum ICloudError: Error, Equatable, LocalizedError {
    /// No session, or Apple no longer accepts it: the user must sign in again.
    case signedOut
    /// Apple's creation limit (error -41015). Roughly 5 new addresses per 30 minutes.
    case rateLimited(message: String)
    /// The account has no Hide My Email (it needs iCloud+).
    case unavailable
    case apple(code: String?, message: String)
    case http(status: Int)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .signedOut:
            return "Your iCloud session has ended. Sign in again."
        case .rateLimited(let message):
            return "Apple's limit on new addresses was reached. Try again in about 30 minutes. (\(message))"
        case .unavailable:
            return "Hide My Email isn't available on this account. It needs an iCloud+ subscription."
        case .apple(let code, let message):
            return code.map { "iCloud error \($0): \(message)" } ?? "iCloud error: \(message)"
        case .http(let status):
            return "iCloud returned HTTP \(status)."
        case .badResponse(let detail):
            return "Unexpected response from iCloud (\(detail))."
        }
    }
}

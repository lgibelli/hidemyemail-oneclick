// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// What iCloud needs to start a new web session without the user: the token
/// Apple's sign-in issued, and the one that marks this browser as trusted (so
/// no 2FA code is asked for). The iCloud page sends both to `accountLogin` when
/// the user signs in; the cookies alone can't renew a session once it lapses.
public struct RenewalToken: Codable, Equatable, Sendable {
    public var sessionToken: String
    public var trustToken: String?
    public var countryCode: String?

    public init(sessionToken: String, trustToken: String? = nil, countryCode: String? = nil) {
        self.sessionToken = sessionToken
        self.trustToken = trustToken
        self.countryCode = countryCode
    }

    /// Reads the message `captureScript` posts. nil if it carries no session token.
    public init?(message: Any) {
        guard let fields = message as? [String: Any],
              let session = fields["dsWebAuthToken"] as? String, !session.isEmpty
        else { return nil }
        self.init(sessionToken: session,
                  trustToken: fields["trustToken"] as? String,
                  countryCode: fields["accountCountryCode"] as? String)
    }

    var loginBody: [String: Any] {
        var body: [String: Any] = ["dsWebAuthToken": sessionToken, "extended_login": true]
        if let trustToken { body["trustToken"] = trustToken }
        if let countryCode { body["accountCountryCode"] = countryCode }
        return body
    }

    /// Name of the script message handler `captureScript` posts to.
    public static let messageName = "accountLogin"

    /// Runs in the www.icloud.com page (never in Apple's sign-in frame, where the
    /// password is typed) and reports the tokens the page sends to `accountLogin`.
    /// Only the three named fields are read; the request itself is left alone.
    public static let captureScript = """
        (() => {
          const original = window.fetch;
          const report = (body) => {
            try {
              const { dsWebAuthToken, trustToken, accountCountryCode } = JSON.parse(body);
              if (!dsWebAuthToken) return;
              window.webkit.messageHandlers.\(messageName).postMessage({
                dsWebAuthToken, trustToken: trustToken || null, accountCountryCode: accountCountryCode || null,
              });
            } catch {}
          };
          window.fetch = function (input, init) {
            try {
              const isRequest = typeof input === "object" && typeof input.url === "string";
              const url = isRequest ? input.url : String(input);
              if (/^https:\\/\\/setup\\.icloud\\.com\\/setup\\/ws\\/1\\/accountLogin(\\?|$)/.test(url)) {
                if (init && typeof init.body === "string") report(init.body);
                else if (isRequest) input.clone().text().then(report, () => {});
              }
            } catch {}
            return original.apply(this, arguments);
          };
        })();
        """
}

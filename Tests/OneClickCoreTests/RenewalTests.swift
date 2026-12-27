// SPDX-License-Identifier: GPL-3.0-or-later
import JavaScriptCore
import XCTest
@testable import OneClickCore

@MainActor
final class RenewalTests: XCTestCase {
    private let jar = CookieJar([
        StoredCookie(name: "X-APPLE-WEBAUTH-USER", value: "u", domain: ".icloud.com"),
        StoredCookie(name: "X-APPLE-WEBAUTH-TOKEN", value: "old", domain: ".icloud.com"),
    ])
    private let token = RenewalToken(sessionToken: "S1", trustToken: "T1", countryCode: "ITA")
    private let ended = StubTransport.Reply(status: 421, body: #"{"success":false,"error":"Invalid session"}"#)
    private static let accountFields = """
        "dsInfo":{"dsid":12345},"isExtendedLogin":true,
        "webservices":{"premiummailsettings":{"url":"https://p68-maildomainws.icloud.com:443"}}
        """
    private let accountBody = "{\(accountFields)}"

    private func assertRefresh(_ client: ICloudClient, throws expected: ICloudError,
                               file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await client.refreshSession()
            XCTFail("expected an error", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ICloudError, expected, file: file, line: line)
        }
    }

    func testLiveSessionIsNotRenewed() async throws {
        let stub = StubTransport([.init(status: 200, body: accountBody)])
        let account = try await ICloudClient(jar: jar, renewal: token, transport: stub).refreshSession()
        XCTAssertEqual(account.extendedLogin, true)
        XCTAssertEqual(stub.requests.map { $0.url?.path }, ["/setup/ws/1/validate"])
    }

    func testEndedSessionIsRenewedWithTheToken() async throws {
        let stub = StubTransport([ended, .init(status: 200, body: accountBody, headers: [
            "Set-Cookie": "X-APPLE-WEBAUTH-TOKEN=new; Domain=.icloud.com; Path=/; Secure; HttpOnly",
            "X-Apple-Session-Token": "S2",
        ])])
        let client = ICloudClient(jar: jar, renewal: token, transport: stub)
        var renewals = 0
        client.onRenew = { renewals += 1 }
        let account = try await client.refreshSession()

        XCTAssertEqual(renewals, 1)
        XCTAssertEqual(account.dsid, "12345")
        XCTAssertEqual(stub.requests.map { $0.url?.path }, ["/setup/ws/1/validate", "/setup/ws/1/accountLogin"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: stub.requests[1].httpBody!) as? [String: Any])
        XCTAssertEqual(body as NSDictionary, ["dsWebAuthToken": "S1", "trustToken": "T1",
                                              "accountCountryCode": "ITA", "extended_login": true])
        XCTAssertEqual(client.jar.header(for: ICloudClient.validateURL),
                       "X-APPLE-WEBAUTH-TOKEN=new; X-APPLE-WEBAUTH-USER=u")
        XCTAssertEqual(client.renewal?.sessionToken, "S2", "a rotated token replaces the old one")
    }

    func testRenewsEvenWhenEveryCookieIsGone() async throws {
        let stub = StubTransport([.init(status: 200, body: accountBody)])
        try await ICloudClient(jar: CookieJar(), renewal: token, transport: stub).refreshSession()
        XCTAssertEqual(stub.requests.map { $0.url?.path }, ["/setup/ws/1/accountLogin"])
        XCTAssertNil(stub.requests[0].value(forHTTPHeaderField: "Cookie"))
    }

    func testWithoutATokenAnEndedSessionMeansSignedOut() async {
        let stub = StubTransport([ended])
        await assertRefresh(ICloudClient(jar: jar, transport: stub), throws: .signedOut)
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testRefusedRenewalMeansSignedOut() async {
        for status in [302, 400, 403, 421] {
            let stub = StubTransport([ended, .init(status: status, body: "{}")])
            await assertRefresh(ICloudClient(jar: jar, renewal: token, transport: stub), throws: .signedOut)
        }
    }

    func testRenewalThatWantsATwoFactorCodeMeansSignedOut() async {
        let stub = StubTransport([ended, .init(status: 200,
            body: "{\(Self.accountFields),\"hsaChallengeRequired\":true}")])
        await assertRefresh(ICloudClient(jar: jar, renewal: token, transport: stub), throws: .signedOut)
    }

    func testOutageIsNotASignOut() async {
        let checkFails = StubTransport([.init(status: 503, body: "")])
        await assertRefresh(ICloudClient(jar: jar, renewal: token, transport: checkFails), throws: .http(status: 503))
        XCTAssertEqual(checkFails.requests.count, 1, "an outage doesn't use up the token")

        let renewalFails = StubTransport([ended, .init(status: 502, body: "")])
        await assertRefresh(ICloudClient(jar: jar, renewal: token, transport: renewalFails), throws: .http(status: 502))
    }

    func testSimultaneousRefreshesShareOneRenewal() async throws {
        let stub = StubTransport([ended, .init(status: 200, body: accountBody)])
        let client = ICloudClient(jar: jar, renewal: token, transport: stub)
        async let first = client.refreshSession()
        async let second = client.refreshSession()
        let accounts = try await [first, second]
        XCTAssertEqual(accounts[0], accounts[1])
        XCTAssertEqual(stub.requests.count, 2)
    }

    // MARK: - Capturing the token from the page

    /// Runs the capture script against a stand-in `window` and returns the
    /// messages it posted and how many requests still went through.
    private func capture(_ call: String) throws -> (messages: [Any], passedThrough: Int) {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var posted = [], passed = 0;
            var window = { fetch: function () { passed++; return "response"; },
                           webkit: { messageHandlers: { \(RenewalToken.messageName): { postMessage: (m) => posted.push(m) } } } };
            """)
        context.evaluateScript(RenewalToken.captureScript)
        let result = context.evaluateScript(call)
        XCTAssertNil(context.exception, "\(String(describing: context.exception))")
        XCTAssertEqual(result?.toString(), "response", "the page still gets its response")
        return (context.objectForKeyedSubscript("posted").toArray(),
                Int(context.objectForKeyedSubscript("passed").toInt32()))
    }

    private let loginURL = "https://setup.icloud.com/setup/ws/1/accountLogin?clientId=x"

    func testCaptureReportsOnlyTheTokens() throws {
        let (messages, passed) = try capture("""
            window.fetch("\(loginURL)", { method: "POST", body: JSON.stringify({
              dsWebAuthToken: "S1", trustToken: "T1", accountCountryCode: "ITA", password: "secret" }) })
            """)
        XCTAssertEqual(passed, 1)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(Set((messages[0] as? [String: Any] ?? [:]).keys),
                       ["dsWebAuthToken", "trustToken", "accountCountryCode"])
        XCTAssertEqual(RenewalToken(message: messages[0]), token)
    }

    func testCaptureHandlesRequestObjectsAndMissingTrustToken() throws {
        let (messages, _) = try capture("""
            window.fetch({ url: "\(loginURL)", clone: () => ({ text: () => ({ then: (ok) => ok('{"dsWebAuthToken":"S1"}') }) }) })
            """)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(RenewalToken(message: messages[0]), RenewalToken(sessionToken: "S1"))
    }

    func testCaptureIgnoresOtherRequests() throws {
        for call in [
            #"window.fetch("https://example.com/setup/ws/1/accountLogin", { body: '{"dsWebAuthToken":"S1"}' })"#,
            #"window.fetch("https://setup.icloud.com/setup/ws/1/validate", { body: '{"dsWebAuthToken":"S1"}' })"#,
            "window.fetch(\"\(loginURL)\", { body: '{\"apple_id\":\"a\",\"password\":\"p\"}' })",
            "window.fetch(\"\(loginURL)\", { body: 'not json' })",
            "window.fetch(\"\(loginURL)\")",
        ] {
            XCTAssertTrue(try capture(call).messages.isEmpty, call)
        }
    }

    func testMessageWithoutASessionTokenIsRejected() {
        XCTAssertNil(RenewalToken(message: ["trustToken": "T1"]))
        XCTAssertNil(RenewalToken(message: ["dsWebAuthToken": ""]))
        XCTAssertNil(RenewalToken(message: "text"))
    }
}

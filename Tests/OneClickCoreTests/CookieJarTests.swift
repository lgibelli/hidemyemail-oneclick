// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import OneClickCore

final class CookieJarTests: XCTestCase {
    private let mailURL = URL(string: "https://p68-maildomainws.icloud.com/v1/hme/generate")!

    func testDomainCookieIsSentToSubdomainsButHostCookieIsNot() {
        let jar = CookieJar([
            StoredCookie(name: "A", value: "1", domain: ".icloud.com"),
            StoredCookie(name: "B", value: "2", domain: "www.icloud.com"),
            StoredCookie(name: "C", value: "3", domain: ".apple.com"),
        ])
        XCTAssertEqual(jar.header(for: mailURL), "A=1")
        XCTAssertEqual(jar.header(for: URL(string: "https://www.icloud.com/")!), "B=2; A=1")
        XCTAssertNil(jar.header(for: URL(string: "https://example.com/")!))
    }

    func testDomainMatchDoesNotMatchLookalikeHosts() {
        let jar = CookieJar([StoredCookie(name: "A", value: "1", domain: ".icloud.com")])
        XCTAssertNil(jar.header(for: URL(string: "https://evilicloud.com/")!))
        XCTAssertEqual(jar.header(for: URL(string: "https://icloud.com/")!), "A=1")
    }

    func testExpiredAndInsecureCookiesAreNotSent() {
        let now = Date()
        let jar = CookieJar([
            StoredCookie(name: "Old", value: "x", domain: ".icloud.com", expires: now.addingTimeInterval(60)),
            StoredCookie(name: "Live", value: "y", domain: ".icloud.com"),
        ])
        XCTAssertEqual(jar.header(for: mailURL, now: now.addingTimeInterval(120)), "Live=y")
        XCTAssertNil(jar.header(for: URL(string: "http://p68-maildomainws.icloud.com/")!))
    }

    func testPathScoping() {
        let jar = CookieJar([StoredCookie(name: "P", value: "1", domain: ".icloud.com", path: "/v1")])
        XCTAssertEqual(jar.header(for: mailURL), "P=1")
        XCTAssertNil(jar.header(for: URL(string: "https://p68-maildomainws.icloud.com/v10/x")!))
        XCTAssertNil(jar.header(for: URL(string: "https://p68-maildomainws.icloud.com/")!))
    }

    func testMoreSpecificCookieWinsOnNameClash() {
        let jar = CookieJar([
            StoredCookie(name: "T", value: "parent", domain: ".icloud.com"),
            StoredCookie(name: "T", value: "child", domain: ".maildomainws.icloud.com"),
        ])
        XCTAssertEqual(jar.header(for: URL(string: "https://p68.maildomainws.icloud.com/")!), "T=child")
    }

    func testSetCookieReplacesAndDeletes() throws {
        var jar = CookieJar([
            StoredCookie(name: "X-APPLE-WEBAUTH-TOKEN", value: "old", domain: ".icloud.com"),
            StoredCookie(name: "Gone", value: "bye", domain: ".icloud.com"),
        ])
        let response = try XCTUnwrap(HTTPURLResponse(
            url: URL(string: "https://setup.icloud.com/setup/ws/1/validate")!,
            statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Set-Cookie":
                "X-APPLE-WEBAUTH-TOKEN=\"new\"; Domain=.icloud.com; Path=/; Secure; HttpOnly, "
                + "Gone=; Domain=.icloud.com; Path=/; Expires=Thu, 01 Jan 1970 00:00:01 GMT"]))
        XCTAssertTrue(jar.absorb(response))
        XCTAssertEqual(jar.header(for: mailURL), "X-APPLE-WEBAUTH-TOKEN=\"new\"")
        XCTAssertFalse(jar.absorb(response), "same cookies again change nothing")
    }

    func testSessionDetection() {
        XCTAssertFalse(CookieJar().hasICloudSession)
        let jar = CookieJar([
            StoredCookie(name: "X-APPLE-WEBAUTH-USER", value: "u", domain: ".icloud.com"),
            StoredCookie(name: "X-APPLE-WEBAUTH-TOKEN", value: "t", domain: ".icloud.com"),
        ])
        XCTAssertTrue(jar.hasICloudSession)
    }

    func testRoundTripThroughJSONAndHTTPCookie() throws {
        // Within Foundation's 400-day cap on cookie lifetimes, whole seconds.
        let expires = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 86_400 * 30).rounded())
        let original = CookieJar([
            StoredCookie(name: "A", value: "1", domain: ".icloud.com", path: "/",
                         expires: expires, secure: true, httpOnly: true),
        ])
        let decoded = try JSONDecoder().decode(CookieJar.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)

        let cookie = try XCTUnwrap(original.cookies[0].httpCookie)
        XCTAssertEqual(cookie.domain, ".icloud.com")
        XCTAssertTrue(cookie.isSecure)
        XCTAssertEqual(StoredCookie(cookie).expires, original.cookies[0].expires)
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import OneClickCore

/// Answers requests from a queue and records what was sent.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    struct Reply { var status: Int; var body: String; var headers: [String: String] = [:] }
    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply: Reply = lock.withLock {
            requests.append(request)
            return replies.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        return (Data(reply.body.utf8), response)
    }
}

@MainActor
final class ICloudClientTests: XCTestCase {
    private let sessionJar = CookieJar([
        StoredCookie(name: "X-APPLE-WEBAUTH-USER", value: "u", domain: ".icloud.com"),
        StoredCookie(name: "X-APPLE-WEBAUTH-TOKEN", value: "t1", domain: ".icloud.com"),
    ])
    private let validateBody = """
        {"dsInfo":{"dsid":12345,"appleId":"someone@example.com","fullName":"Some One",
                   "isHideMyEmailFeatureAvailable":true},
         "webservices":{"premiummailsettings":{"url":"https://p68-maildomainws.icloud.com:443","status":"active"}}}
        """

    func testValidateReadsAccountAndRotatesCookies() async throws {
        let stub = StubTransport([.init(status: 200, body: validateBody, headers: [
            "Set-Cookie": "X-APPLE-WEBAUTH-TOKEN=t2; Domain=.icloud.com; Path=/; Secure; HttpOnly",
        ])])
        let client = ICloudClient(jar: sessionJar, transport: stub)
        var saved: CookieJar?
        client.onJarChange = { saved = $0 }

        let account = try await client.validateSession()
        XCTAssertEqual(account.dsid, "12345")
        XCTAssertEqual(account.appleID, "someone@example.com")
        XCTAssertEqual(account.mailServiceURL.host, "p68-maildomainws.icloud.com")
        XCTAssertEqual(account.hideMyEmailAvailable, true)

        let request = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"),
                       "X-APPLE-WEBAUTH-TOKEN=t1; X-APPLE-WEBAUTH-USER=u")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://www.icloud.com")
        XCTAssertEqual(saved?.header(for: URL(string: "https://setup.icloud.com/")!),
                       "X-APPLE-WEBAUTH-TOKEN=t2; X-APPLE-WEBAUTH-USER=u")
    }

    func testValidateWithDeadSessionMeansSignedOut() async {
        let stub = StubTransport([.init(status: 421,
            body: #"{"success":false,"error":"Missing X-APPLE-WEBAUTH-TOKEN cookie"}"#)])
        let client = ICloudClient(jar: sessionJar, transport: stub)
        do {
            try await client.validateSession()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ICloudError, .signedOut)
        }
    }

    func testNoCookiesMeansSignedOutWithoutAnyRequest() async {
        let stub = StubTransport([])
        let client = ICloudClient(jar: CookieJar(), transport: stub)
        do {
            try await client.validateSession()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ICloudError, .signedOut)
            XCTAssertTrue(stub.requests.isEmpty)
        }
    }

    func testCreateAddressGeneratesThenReserves() async throws {
        let stub = StubTransport([
            .init(status: 200, body: validateBody),
            .init(status: 200, body: #"{"success":true,"result":{"hme":"quiet.otter_42@icloud.com"}}"#),
            .init(status: 200, body: #"{"success":true,"result":{"hme":{"hme":"quiet.otter_42@icloud.com"}}}"#),
        ])
        let client = ICloudClient(jar: sessionJar, clientID: "CID", transport: stub)
        try await client.validateSession()
        let address = try await client.createAddress(label: "example.com", note: "test note")

        XCTAssertEqual(address, "quiet.otter_42@icloud.com")
        let generate = stub.requests[1], reserve = stub.requests[2]
        XCTAssertEqual(generate.url?.path, "/v1/hme/generate")
        XCTAssertEqual(generate.url?.host, "p68-maildomainws.icloud.com")
        let query = URLComponents(url: generate.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(query.contains(URLQueryItem(name: "dsid", value: "12345")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "clientId", value: "CID")))
        XCTAssertEqual(reserve.url?.path, "/v1/hme/reserve")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: reserve.httpBody!) as? [String: String])
        XCTAssertEqual(body, ["hme": "quiet.otter_42@icloud.com", "label": "example.com", "note": "test note"])
    }

    func testRateLimitIsRecognised() async throws {
        let stub = StubTransport([
            .init(status: 200, body: validateBody),
            .init(status: 200, body: #"{"success":false,"error":{"errorCode":"-41015","errorMessage":"Limit reached"}}"#),
        ])
        let client = ICloudClient(jar: sessionJar, transport: stub)
        try await client.validateSession()
        do {
            _ = try await client.createAddress(label: "x", note: "y")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ICloudError, .rateLimited(message: "Limit reached"))
        }
    }

    func testErrorShapes() {
        XCTAssertEqual(ICloudClient.error(from: ["reason": "Invalid X-APPLE-WEBAUTH-USER cookie", "error": 1], status: 401),
                       .signedOut)
        XCTAssertEqual(ICloudClient.error(from: ["error": ["errorCode": -41015, "errorMessage": "m"]], status: 200),
                       .rateLimited(message: "m"))
        XCTAssertEqual(ICloudClient.error(from: ["error": ["errorCode": "-40001", "errorMessage": "Bad label"]], status: 200),
                       .apple(code: "-40001", message: "Bad label"))
        XCTAssertEqual(ICloudClient.error(from: nil, status: 503), .http(status: 503))
        XCTAssertEqual(ICloudClient.error(from: ["error": "Could not load session"], status: 500),
                       .apple(code: nil, message: "Could not load session"), "an outage is not a sign-out")
    }

    func testMailServiceURLFallsBackToPartition() {
        XCTAssertEqual(
            ICloudClient.mailServiceURL(webservices: [:], partition: 31)?.absoluteString,
            "https://p31-maildomainws.icloud.com")
        XCTAssertEqual(
            ICloudClient.mailServiceURL(
                webservices: ["contacts": ["url": "https://p99-contactsws.icloud.com:443"]], partition: nil
            )?.absoluteString,
            "https://p99-maildomainws.icloud.com")
        XCTAssertNil(ICloudClient.mailServiceURL(webservices: [:], partition: nil))
    }

    func testWebClientInfoFromPageRequests() {
        let info = WebClientInfo.fallback.updated(fromRequestURLs: [
            "https://www.icloud.com/system/icloud.com/current/main.js",
            "https://setup.icloud.com/setup/ws/1/validate?clientBuildNumber=2650Build3&clientMasteringNumber=2650B3&clientId=x",
        ])
        XCTAssertEqual(info.buildNumber, "2650Build3")
        XCTAssertEqual(info.masteringNumber, "2650B3")
    }

    func testLabels() {
        XCTAssertEqual(Labels.label(forPage: "https://www.Example.com/signup?x=1"), "example.com")
        XCTAssertEqual(Labels.label(forPage: "http://shop.example.co.uk"), "shop.example.co.uk")
        XCTAssertNil(Labels.label(forPage: "about:blank"))
        XCTAssertNil(Labels.label(forPage: "file:///Users/me/a.html"))
        XCTAssertEqual(Labels.fallback(date: Date(timeIntervalSince1970: 0)).prefix(9), "OneClick ")
    }
}

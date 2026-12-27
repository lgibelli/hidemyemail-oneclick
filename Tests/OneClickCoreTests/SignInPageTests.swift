// SPDX-License-Identifier: GPL-3.0-or-later
import JavaScriptCore
import XCTest
@testable import OneClickCore

final class SignInPageTests: XCTestCase {
    func testPasskeyOptionIsTurnedOffAndTheRestIsKept() throws {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
            var onLoad, calls = [], window = {};
            var document = { addEventListener: (type, listener, capture) => { if (type === "load" && capture) onLoad = listener; } };
            """)
        context.evaluateScript(SignInPage.hidePasskeyScript)
        context.evaluateScript("""
            onLoad();  // some other resource: Apple's form script isn't there yet
            window.AppleID = { service: { auth: { init: (options) => { calls.push(options); return "started"; } } } };
            onLoad(); onLoad();
            var result = window.AppleID.service.auth.init({ locale: "it_IT", features: { rememberMe: true, enableSwpAuth: true } });
            window.AppleID.service.auth.init({ locale: "it_IT" });
            """)
        XCTAssertNil(context.exception, "\(String(describing: context.exception))")
        XCTAssertEqual(context.evaluateScript("result").toString(), "started")
        XCTAssertEqual(context.evaluateScript("JSON.stringify(calls)").toString(),
                       #"[{"locale":"it_IT","features":{"rememberMe":true,"enableSwpAuth":false}},{"locale":"it_IT"}]"#)
    }
}

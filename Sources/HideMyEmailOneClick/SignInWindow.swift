// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import OneClickCore
import WebKit

/// A window showing www.icloud.com. The user signs in on Apple's own page; once
/// the cookie store holds a session, the app checks it with Apple and, if it is
/// accepted, takes the cookies and closes the window. The password never
/// passes through the app's code, only through Apple's page.
@MainActor
final class SignInWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate,
    WKUIDelegate, WKHTTPCookieStoreObserver, WKScriptMessageHandler
{
    typealias Attempt = (_ cookies: [HTTPCookie], _ web: WebClientInfo, _ renewal: RenewalToken?) async -> Bool

    private let webView: WKWebView
    private let statusLabel = NSTextField(labelWithString: "")
    private let attempt: Attempt
    private let onFinish: (_ signedIn: Bool) -> Void
    private var checkPending = false
    private var checking = false
    private var checkAgain = false
    private var renewal: RenewalToken?
    private var lastTriedSession: String?
    private var finished = false

    init(seed: [HTTPCookie], attempt: @escaping Attempt, onFinish: @escaping (Bool) -> Void) {
        self.attempt = attempt
        self.onFinish = onFinish

        let config = WKWebViewConfiguration()
        // Nothing is written to disk here: the session is kept only in the Keychain.
        config.websiteDataStore = .nonPersistent()
        config.applicationNameForUserAgent = Self.safariUserAgentSuffix
        // Main frame only: Apple's password form is in a frame of its own.
        for script in [RenewalToken.captureScript, SignInPage.hidePasskeyScript] {
            config.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        webView = WKWebView(frame: .zero, configuration: config)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Sign in to iCloud"
        window.minSize = NSSize(width: 420, height: 520)
        super.init(window: window)
        window.delegate = self
        window.contentView = makeContent()
        window.center()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        config.userContentController.add(self, name: RenewalToken.messageName)
        setStatus("Sign in with your Apple Account. Tick “Keep me signed in” so the session lasts longer.")

        let store = config.websiteDataStore.httpCookieStore
        Task {
            for cookie in seed { await store.setCookie(cookie) }
            store.add(self)
            webView.load(URLRequest(url: URL(string: "https://www.icloud.com/")!))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Detecting the signed-in session

    /// The page is signing in; keep the token that can renew the session later.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == "www.icloud.com",
              let token = RenewalToken(message: message.body) else { return }
        renewal = token
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in self.scheduleCheck() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        scheduleCheck()
    }

    /// Cookies arrive in bursts during sign-in; wait for them to settle.
    private func scheduleCheck() {
        guard !checkPending, !finished else { return }
        checkPending = true
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            checkPending = false
            await check()
        }
    }

    private func check() async {
        guard !finished else { return }
        // One at a time, or a slow check and the next one would both sign in.
        if checking {
            checkAgain = true
            return
        }
        checking = true
        defer {
            checking = false
            if checkAgain {
                checkAgain = false
                scheduleCheck()
            }
        }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let jar = CookieJar(httpCookies: cookies)
        guard jar.hasICloudSession else { return }
        // Try each distinct session once (a stale preloaded one fails, then the
        // fresh one from the user's sign-in gets its turn).
        let session = jar.header(for: ICloudClient.validateURL)
        guard session != lastTriedSession else { return }
        lastTriedSession = session

        setStatus("Checking the session with Apple…")
        var web = WebClientInfo.fallback.updated(fromRequestURLs: await pageRequestURLs())
        if let agent = await evaluate("navigator.userAgent") as? String { web.userAgent = agent }

        if await attempt(cookies, web, renewal) {
            finished = true
            close()
        } else {
            setStatus("Waiting for you to finish signing in…")
        }
    }

    /// URLs the iCloud page has requested; they carry its build numbers.
    private func pageRequestURLs() async -> [String] {
        await evaluate("performance.getEntriesByType('resource').map(e => e.name)") as? [String] ?? []
    }

    private func evaluate(_ script: String) async -> Any? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { result, _ in continuation.resume(returning: result) }
        }
    }

    // MARK: - Window and web view plumbing

    func windowWillClose(_ notification: Notification) {
        webView.configuration.websiteDataStore.httpCookieStore.remove(self)
        // The content controller holds its handler strongly.
        webView.configuration.userContentController.removeScriptMessageHandler(forName: RenewalToken.messageName)
        webView.stopLoading()
        onFinish(finished)
    }

    /// Apple's page sometimes opens links in a new window; keep them in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    private func setStatus(_ text: String) {
        statusLabel.stringValue = text
    }

    private func makeContent() -> NSView {
        let container = NSView()
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 2
        for view in [webView, statusLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: webView.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            statusLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -8),
        ])
        return container
    }

    /// Makes the web view's user agent match the installed Safari's, so iCloud
    /// treats it as the supported browser it is.
    private static var safariUserAgentSuffix: String {
        let version = Bundle(path: "/Applications/Safari.app")?
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "26.0"
        return "Version/\(version) Safari/605.1.15"
    }
}

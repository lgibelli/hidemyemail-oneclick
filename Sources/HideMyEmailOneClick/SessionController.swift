// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import OneClickCore
import os

let log = Logger(subsystem: "io.github.lgibelli.hidemyemail-oneclick", category: "session")

/// What is kept in the Keychain between launches.
struct SavedSession: Codable {
    var jar = CookieJar()
    /// nil once Apple has rejected the session; the jar is kept so its
    /// apple.com trust cookies can make the next sign-in shorter.
    var account: Account?
    /// nil for sessions saved by versions before renewal existed.
    var renewal: RenewalToken?
    var web = WebClientInfo.fallback
    var signedInAt: Date?
    var lastChecked: Date?
}

/// Owns the iCloud session: loads and saves it, keeps it alive, and creates addresses.
@MainActor
final class SessionController {
    /// How often to check in with Apple so the session isn't dropped as idle.
    static let keepAliveInterval: TimeInterval = 30 * 60
    static let note = "Created with HideMyEmail OneClick"

    private(set) var saved: SavedSession
    private var client: ICloudClient
    private var timer: Timer?
    /// Called on the main actor whenever sign-in state or account details change.
    var onChange: (() -> Void)?
    /// Called when a background check finds that Apple ended the session.
    var onExpired: (() -> Void)?

    var isSignedIn: Bool { saved.account != nil && (saved.jar.hasICloudSession || saved.renewal != nil) }
    var account: Account? { saved.account }

    /// Cookies to preload into the sign-in window.
    var seedCookies: [HTTPCookie] { saved.jar.cookies.compactMap(\.httpCookie) }

    init() {
        if let data = Keychain.load(),
           let decoded = try? JSONDecoder().decode(SavedSession.self, from: data) {
            saved = decoded
        } else {
            saved = SavedSession()
        }
        client = ICloudClient(jar: CookieJar())
        rebuildClient()
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Self.keepAliveInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.keepAlive() }
        }
        timer?.tolerance = 60
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Give the network a moment to come back after sleep.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15 * NSEC_PER_SEC)
                await self?.keepAlive()
            }
        }
        Task { await keepAlive() }
    }

    /// Checks the session with Apple, which also refreshes its cookies, and
    /// renews it if Apple has ended it.
    func keepAlive() async {
        guard saved.account != nil else { return }
        do {
            try await refresh()
        } catch ICloudError.signedOut {
            markExpired()
            onExpired?()
        } catch {
            // Offline or a transient iCloud error: try again next time.
            log.error("Keep-alive failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func createAddress(label: String) async throws -> String {
        guard isSignedIn else { throw ICloudError.signedOut }
        do {
            return try await client.createAddress(label: label, note: Self.note)
        } catch ICloudError.signedOut {
            // Refresh the session and try again. Only a refusal from Apple means
            // the user has to sign in; being offline, say, does not.
            do {
                try await refresh()
            } catch ICloudError.signedOut {
                markExpired()
                throw ICloudError.signedOut
            }
            return try await client.createAddress(label: label, note: Self.note)
        }
    }

    /// Takes the cookies from a finished web sign-in. Returns true if Apple
    /// accepts them; the saved session is only replaced then.
    func adopt(cookies: [HTTPCookie], web: WebClientInfo, renewal: RenewalToken?) async -> Bool {
        let candidate = ICloudClient(jar: CookieJar(httpCookies: cookies), renewal: renewal, web: web,
                                     clientID: Self.clientID)
        do {
            let account = try await candidate.validateSession()
            saved = SavedSession(jar: candidate.jar, account: account, renewal: candidate.renewal, web: web,
                                 signedInAt: Date(), lastChecked: Date())
            rebuildClient()
            persist()
            onChange?()
            log.notice("Signed in; mail service at \(account.mailServiceURL.host ?? "?", privacy: .public), \(self.sessionSummary, privacy: .public)")
            return true
        } catch {
            log.notice("Sign-in candidate rejected: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func signOut() {
        Keychain.delete()
        saved = SavedSession()
        rebuildClient()
        onChange?()
    }

    // MARK: - Private

    private func refresh() async throws {
        let client = self.client
        let account: Account
        do {
            account = try await client.refreshSession()
        } catch {
            // A sign-in or sign-out that finished meanwhile wins, here and below.
            guard client === self.client else { return }
            throw error
        }
        guard client === self.client else { return }
        saved.account = account
        saved.renewal = client.renewal
        saved.lastChecked = Date()
        persist()
        onChange?()
    }

    private func markExpired() {
        guard saved.account != nil else { return }
        let hours = saved.signedInAt.map { Int(Date().timeIntervalSince($0) / 3600) } ?? -1
        log.notice("Apple ended the session \(hours) h after sign-in, \(self.sessionSummary, privacy: .public)")
        saved.account = nil
        saved.renewal = nil
        rebuildClient()
        persist()
        onChange?()
    }

    private func rebuildClient() {
        let client = ICloudClient(jar: saved.jar, account: saved.account, renewal: saved.renewal,
                                  web: saved.web, clientID: Self.clientID)
        self.client = client
        client.onRenew = { log.notice("Apple ended the session; renewed it without a sign-in") }
        client.onJarChange = { [weak self, weak client] jar in
            // A replaced client may still have a request in flight; its cookies are stale.
            guard let self, let client, client === self.client else { return }
            self.saved.jar = jar
            self.saved.renewal = client.renewal
            self.persist()
        }
    }

    /// For the log: what decides how long the session can last. No secrets.
    private var sessionSummary: String {
        let extended = saved.account?.extendedLogin.map { $0 ? "yes" : "no" } ?? "unknown"
        return "keep me signed in: \(extended), renewable: \(saved.renewal == nil ? "no" : "yes")"
    }

    private func persist() {
        do {
            try Keychain.save(try JSONEncoder().encode(saved))
        } catch {
            log.error("Could not save session: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A per-install client id, as the iCloud web app keeps one per browser.
    private static var clientID: String {
        let key = "clientID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString.uppercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
}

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

    var isSignedIn: Bool { saved.account != nil && saved.jar.hasICloudSession }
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

    /// Checks the session with Apple, which also refreshes its cookies.
    func keepAlive() async {
        guard isSignedIn else { return }
        do {
            try await validate()
        } catch ICloudError.signedOut {
            log.notice("Keep-alive: Apple ended the session")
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
            // The token may just be stale. A session check renews it if Apple
            // still accepts the session; otherwise the user has to sign in.
            do {
                try await validate()
            } catch {
                markExpired()
                throw ICloudError.signedOut
            }
            return try await client.createAddress(label: label, note: Self.note)
        }
    }

    /// Takes the cookies from a finished web sign-in. Returns true if Apple
    /// accepts them; the saved session is only replaced then.
    func adopt(cookies: [HTTPCookie], web: WebClientInfo) async -> Bool {
        let candidate = ICloudClient(jar: CookieJar(httpCookies: cookies), web: web,
                                     clientID: Self.clientID)
        do {
            let account = try await candidate.validateSession()
            saved = SavedSession(jar: candidate.jar, account: account, web: web,
                                 signedInAt: Date(), lastChecked: Date())
            rebuildClient()
            persist()
            onChange?()
            log.notice("Signed in; mail service at \(account.mailServiceURL.host ?? "?", privacy: .public)")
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

    private func validate() async throws {
        let account = try await client.validateSession()
        saved.account = account
        saved.lastChecked = Date()
        persist()
        onChange?()
    }

    private func markExpired() {
        guard saved.account != nil else { return }
        saved.account = nil
        rebuildClient()
        persist()
        onChange?()
    }

    private func rebuildClient() {
        client = ICloudClient(jar: saved.jar, account: saved.account, web: saved.web,
                              clientID: Self.clientID)
        client.onJarChange = { [weak self] jar in
            guard let self else { return }
            self.saved.jar = jar
            self.persist()
        }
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

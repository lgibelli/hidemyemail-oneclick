// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Sparkle

/// Self-updates, via Sparkle.
///
/// The feed is `appcast.xml` on the latest GitHub release, but the feed is only
/// a hint: an update installs only if its archive is signed with the Ed25519
/// key whose public half is in Info.plist, and the app inside is signed by the
/// same team as the running one.
///
/// Updates download in the background (SUAutomaticallyUpdate). Sparkle would
/// then wait for the app to quit, which a menu bar app rarely does, so once an
/// update is ready it is installed right away (Sparkle relaunches the app),
/// as soon as the user isn't in the middle of something.
@MainActor
final class Updater: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    /// Whether now is a good moment to relaunch: nothing in progress, no window open.
    var isIdle: () -> Bool = { true }

    private var controller: SPUStandardUpdaterController?
    private var pendingInstall: (() -> Void)?
    private var retry: Timer?

    override init() {
        super.init()
        // Sparkle needs a real app bundle; `swift run` has none.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self,
                                                  userDriverDelegate: self)
    }

    var isAvailable: Bool { controller != nil }
    var canCheckForUpdates: Bool { controller?.updater.canCheckForUpdates ?? false }

    var installsAutomatically: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    // MARK: - Installing as soon as it's convenient

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let version = item.displayVersionString
        MainActor.assumeIsolated {
            log.notice("Update \(version, privacy: .public) downloaded; installing when idle")
            pendingInstall = immediateInstallHandler
            installWhenIdle()
        }
        return true  // we take over: install now-ish instead of on quit
    }

    private func installWhenIdle() {
        retry?.invalidate()
        guard let install = pendingInstall else { return }
        if isIdle() {
            pendingInstall = nil
            install()  // Sparkle installs, quits and relaunches the app
        } else {
            retry = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.installWhenIdle() }
            }
        }
    }

    // MARK: - Alerts for a dockless app

    // When automatic installs are off, Sparkle shows an alert for a new version.
    // A menu bar app can't bring that to the front on its own, so it joins the
    // Dock while an update is on screen and leaves it afterwards.

    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.regular) }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
    }
}

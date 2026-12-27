// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Carbon.HIToolbox
import OneClickCore
import ServiceManagement
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private let session = SessionController()
    private let recents = RecentAddresses()
    private let updater = Updater()
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var signInWindow: SignInWindowController?
    /// Work to resume once the user has signed in (the address they asked for).
    private var afterSignIn: (() -> Void)?
    private var busy = false
    private var iconReset: Task<Void, Never>?

    private static let hotKeyDisplay = "⌃⌥⌘E"
    private var nameAfterWebsite: Bool {
        get { UserDefaults.standard.object(forKey: "nameAfterWebsite") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "nameAfterWebsite") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        showIcon(.idle)

        hotKey = HotKey(keyCode: kVK_ANSI_E, modifiers: cmdKey | optionKey | controlKey) { [weak self] in
            self?.newAddress(askForLabel: false)
        }
        if hotKey == nil { log.error("Could not register \(Self.hotKeyDisplay, privacy: .public)") }

        if Bundle.main.bundleIdentifier != nil {  // notifications need a real app bundle
            UNUserNotificationCenter.current().delegate = self
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
        }

        session.onChange = { [weak self] in self?.showIcon(.idle) }
        session.onExpired = { [weak self] in
            self?.notify("iCloud session ended",
                         "Choose Sign In from the HideMyEmail OneClick menu to keep creating addresses.")
        }
        session.start()
        updater.isIdle = { [weak self] in
            guard let self else { return true }
            return !self.busy && self.signInWindow == nil
        }

        // `open -a "HideMyEmail OneClick" --args --sign-in` opens the sign-in window right away.
        if CommandLine.arguments.contains("--sign-in") || (!session.isSignedIn && session.saved.signedInAt == nil) {
            signIn(then: nil)
        }
    }

    // MARK: - Creating an address

    @objc private func newAddressClicked() { newAddress(askForLabel: false) }
    @objc private func newAddressWithLabelClicked() { newAddress(askForLabel: true) }

    private func newAddress(askForLabel: Bool) {
        guard !busy else { return }
        // Read this before anything activates the app and changes what's in front.
        let frontApp = NSWorkspace.shared.frontmostApplication
        busy = true
        showIcon(.working)
        Task {
            var label = await FrontmostContext.label(for: frontApp, useBrowserTab: nameAfterWebsite)
            if askForLabel {
                guard let chosen = promptForLabel(suggestion: label) else {
                    busy = false
                    showIcon(.idle)
                    return
                }
                label = chosen
            }
            await create(label: label)
        }
    }

    private func create(label: String) async {
        guard session.isSignedIn else {
            busy = false
            showIcon(.idle)
            signIn { [weak self] in self?.resume(label: label) }
            return
        }
        busy = true
        showIcon(.working)
        do {
            let address = try await session.createAddress(label: label)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(address, forType: .string)
            recents.add(address: address, label: label)
            busy = false
            flash(.done)
            notify("Copied \(address)", "New Hide My Email address, labelled “\(label)”.")
        } catch ICloudError.signedOut {
            busy = false
            showIcon(.idle)
            signIn { [weak self] in self?.resume(label: label) }
        } catch {
            busy = false
            flash(.failed)
            log.error("Could not create an address: \(error.localizedDescription, privacy: .public)")
            await reportFailure("Couldn't create an address", error.localizedDescription)
        }
    }

    /// Shows an error as a notification or, if the user has turned those off for
    /// this app, as an alert: a failed click must not go unexplained.
    private func reportFailure(_ title: String, _ body: String) async {
        if Bundle.main.bundleIdentifier != nil {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            if settings.authorizationStatus == .authorized, settings.alertSetting == .enabled,
               settings.alertStyle != .none {
                notify(title, body)
                return
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.runModal()
    }

    private func resume(label: String) {
        Task { await create(label: label) }
    }

    private func promptForLabel(suggestion: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "New Hide My Email address"
        alert.informativeText = "Label it so you can tell later where you used it."
        let field = NSTextField(string: suggestion)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let label = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? suggestion : label
    }

    // MARK: - Signing in

    @objc private func signInClicked() { signIn(then: nil) }

    private func signIn(then next: (() -> Void)?) {
        if let next { afterSignIn = next }
        if let signInWindow {
            signInWindow.present()
            return
        }
        let window = SignInWindowController(
            seed: session.seedCookies,
            attempt: { [weak self] cookies, web, renewal in
                await self?.session.adopt(cookies: cookies, web: web, renewal: renewal) ?? false
            },
            onFinish: { [weak self] signedIn in
                guard let self else { return }
                self.signInWindow = nil
                let next = self.afterSignIn
                self.afterSignIn = nil
                if signedIn { next?() }
            })
        signInWindow = window
        window.present()
    }

    @objc private func signOutClicked() {
        session.signOut()
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let create = item("New Address", #selector(newAddressClicked))
        create.keyEquivalent = "e"
        create.keyEquivalentModifierMask = [.command, .option, .control]
        menu.addItem(create)
        menu.addItem(item("New Address with Label…", #selector(newAddressWithLabelClicked)))

        let recent = recents.items
        if !recent.isEmpty {
            menu.addItem(.separator())
            menu.addItem(header("Recent — click to copy"))
            for entry in recent.prefix(5) {
                let row = item(entry.address, #selector(copyRecent(_:)))
                row.toolTip = entry.label
                row.representedObject = entry.address
                menu.addItem(row)
            }
        }

        menu.addItem(.separator())
        if session.isSignedIn, let account = session.account {
            menu.addItem(header("Signed in as \(account.appleID ?? account.fullName ?? "iCloud user")"))
            if let checked = session.saved.lastChecked {
                let ago = RelativeDateTimeFormatter().localizedString(for: checked, relativeTo: Date())
                menu.addItem(header("Session refreshed \(ago)"))
            }
            menu.addItem(item("Sign Out", #selector(signOutClicked)))
        } else {
            menu.addItem(header(session.saved.signedInAt == nil ? "Not signed in" : "iCloud session ended"))
            menu.addItem(item("Sign In…", #selector(signInClicked)))
        }

        menu.addItem(.separator())
        let website = item("Name Addresses After Current Website", #selector(toggleNameAfterWebsite))
        website.state = nameAfterWebsite ? .on : .off
        menu.addItem(website)
        let login = item("Open at Login", #selector(toggleOpenAtLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(item("Manage Addresses on iCloud.com", #selector(openICloud)))
        if updater.isAvailable {
            menu.addItem(.separator())
            let check = item("Check for Updates…", #selector(checkForUpdates))
            check.isEnabled = updater.canCheckForUpdates
            menu.addItem(check)
            let auto = item("Install Updates Automatically", #selector(toggleAutomaticUpdates))
            auto.state = updater.installsAutomatically ? .on : .off
            menu.addItem(auto)
        }
        menu.addItem(.separator())
        let quit = item("Quit HideMyEmail OneClick", #selector(NSApplication.terminate(_:)))
        quit.target = NSApp
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func header(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc private func copyRecent(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
        flash(.done)
    }

    @objc private func toggleNameAfterWebsite() { nameAfterWebsite.toggle() }

    @objc private func toggleOpenAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            notify("Couldn't change Open at Login", error.localizedDescription)
        }
    }

    @objc private func checkForUpdates() { updater.checkForUpdates() }

    @objc private func toggleAutomaticUpdates() { updater.installsAutomatically.toggle() }

    @objc private func openICloud() {
        NSWorkspace.shared.open(URL(string: "https://www.icloud.com/icloudplus/")!)
    }

    /// Without a main menu, ⌘C/⌘V/⌘A don't work in the sign-in page's fields.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    // MARK: - Icon and notifications

    private enum IconState { case idle, working, done, failed }

    private func showIcon(_ state: IconState) {
        if state == .idle, busy { return }
        let symbol: String
        switch state {
        case .idle: symbol = session.isSignedIn ? "envelope.badge.shield.half.filled" : "envelope.badge"
        case .working: symbol = "ellipsis.circle"
        case .done: symbol = "checkmark.circle"
        case .failed: symbol = "exclamationmark.triangle"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "HideMyEmail OneClick")
            ?? NSImage(systemSymbolName: "envelope", accessibilityDescription: "HideMyEmail OneClick")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    /// Shows a result icon for a moment, then the normal one.
    private func flash(_ state: IconState) {
        iconReset?.cancel()
        showIcon(state)
        iconReset = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            showIcon(.idle)
        }
    }

    private func notify(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else {
            log.notice("\(title, privacy: .public): \(body, privacy: .public)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions
    {
        [.banner]
    }
}

/// The last few addresses created, for copying again from the menu.
struct RecentAddresses {
    struct Entry: Codable { var address: String; var label: String; var created: Date }
    private let key = "recentAddresses"

    var items: [Entry] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    func add(address: String, label: String) {
        let updated = [Entry(address: address, label: label, created: Date())] + items.prefix(9)
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(updated)), forKey: key)
    }
}

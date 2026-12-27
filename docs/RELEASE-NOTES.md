# Release notes

Each version's section is shown in the update alert and on the GitHub release.
The heading must be exactly `# HideMyEmail OneClick <version>`.

# HideMyEmail OneClick 0.2.1

- Fewer sign-ins: when Apple ends the iCloud session, the app now starts a new
  one by itself instead of asking you to sign in again. To turn this on, choose
  Sign Out and then Sign In… once after updating.
- Being offline or an iCloud outage no longer signs you out.
- Errors such as Apple's limit on new addresses are shown in an alert when
  notifications are turned off for the app.
- The sign-in window no longer offers passkeys, which macOS allows only in
  approved web browsers.

# HideMyEmail OneClick 0.2.0

- Updates itself: new versions download in the background and install, with a
  relaunch, when you're not using the app. "Check for Updates…" and "Install
  Updates Automatically" are in the menu.
- Releases are signed with a Developer ID and notarized by Apple, so the app
  opens without a Gatekeeper warning.

# HideMyEmail OneClick 0.1.0

- First version: one-click Hide My Email addresses from the menu bar or with
  ⌃⌥⌘E, labelled with the current website, session kept alive in the background.

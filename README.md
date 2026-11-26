# HideMyEmail OneClick

A small macOS menu bar app that creates a new iCloud **Hide My Email** address
in one click (or with **⌃⌥⌘E** from anywhere), copies it to the clipboard, and
labels it with the website you're on.

Requires macOS 13 or later and an iCloud+ subscription (Hide My Email is part of iCloud+).

## Features

- **New Address**: creates and reserves an address, then copies it to the clipboard.
- **Automatic labels**: if Safari, Chrome, Brave, Edge, Arc, Vivaldi or Opera is in
  front, the address is labelled with the site's domain (e.g. `example.com`).
  Otherwise it is labelled with the front app's name. You can turn this off in the menu.
- **New Address with Label…**: choose the label yourself.
- **Recent**: the last few addresses, one click to copy again.
- **Session kept alive**: the app checks in with iCloud every 30 minutes and
  after your Mac wakes, and saves the refreshed cookies.
- Open at Login, no Dock icon.

## Install

Build from source (needs Xcode or the Swift toolchain):

```sh
git clone https://github.com/lgibelli/hidemyemail-oneclick.git
cd hidemyemail-oneclick
make install        # builds, copies to /Applications and opens it
```

The app opens a sign-in window on first launch. Sign in with your Apple
Account there, and tick **Keep me signed in**.

### Signing

`make app` signs ad-hoc by default. The Keychain trusts the app by its
signature, and an ad-hoc signature changes with every build, so macOS asks
again for access to the saved session after each rebuild. If you have an
Apple Development or Developer ID certificate, sign with it instead:

```sh
security find-identity -v -p codesigning
SIGN_IDENTITY="<identity hash or name>" make install
```

## How sign-in works

Apple has no public API for Hide My Email. The app uses the same private web
endpoints that www.icloud.com uses, authenticated with an iCloud web session:

1. **Sign in.** The app shows www.icloud.com in a WebKit window (the engine
   Safari uses). You sign in on Apple's own page, including two-factor
   authentication. The app never sees or stores your password.
2. **Capture.** When the page's cookie store holds a session, the app reads the
   cookies (including the `HttpOnly` ones that page scripts can't see) and
   checks them with Apple (`setup.icloud.com/setup/ws/1/validate`). If Apple
   accepts them, the app saves them to your login Keychain and closes the window.
   The web view keeps nothing on disk.
3. **Use.** Creating an address takes two calls to your account's mail-domain
   service, `/v1/hme/generate` then `/v1/hme/reserve`, carrying those cookies.
4. **Refresh.** iCloud sends a new session token with its responses. The app
   applies every `Set-Cookie` it receives and checks the session every 30
   minutes and on wake, so the session doesn't lapse for being idle.
5. **Expiry.** Apple still ends web sessions after a while, whatever the app
   does. When that happens the menu shows **Sign In…** and you get a
   notification. The next sign-in may be shorter, because the app keeps Apple's
   "trusted browser" cookies.

Passkey sign-in may not work in the embedded window. Use your email, password and a 2FA code.

## Limits

Apple limits how many addresses you can create (reported as about 5 per 30
minutes, and around 700 in total). If you hit the limit, the app tells you
to try again later. It does not work around the limit.

## Privacy

- Session cookies stay in your login Keychain (item `hidemyemail-oneclick`).
- The app talks only to Apple's iCloud servers. It has no analytics or telemetry.
- The recent-addresses list and settings are stored in the app's preferences.
- **Sign Out** deletes the saved session from the Keychain.

## Development

```sh
swift build        # debug build
swift test         # unit tests (cookie handling, API client, labels)
make run           # build the .app and open it
```

The code is in two parts:

- `Sources/OneClickCore`: cookie jar, iCloud client and label logic, all unit-tested.
- `Sources/HideMyEmailOneClick`: the AppKit app: status menu, sign-in window,
  global hotkey, Keychain and browser-tab labels.

## Disclaimer

This is an independent project. It is not affiliated with, endorsed by or
sponsored by Apple Inc. Apple, iCloud and Hide My Email are trademarks of Apple
Inc. It uses undocumented iCloud endpoints that Apple can change at any time.

## License

[GNU General Public License v3.0 or later](LICENSE).

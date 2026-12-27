<p align="center"><img src="docs/images/icon.png" width="128" alt="HideMyEmail OneClick icon"></p>

<h1 align="center">HideMyEmail OneClick</h1>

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
  after your Mac wakes, saves the refreshed cookies, and renews the session
  when Apple ends it.
- Open at Login, no Dock icon.

## Install

Download **[HideMyEmail-OneClick.zip](https://github.com/lgibelli/hidemyemail-oneclick/releases/latest/download/HideMyEmail-OneClick.zip)**,
unzip it and move **HideMyEmail OneClick** to Applications. Releases are signed
with a Developer ID and notarized by Apple, so they open normally.

The app opens a sign-in window on first launch. Sign in with your Apple
Account there, and tick **Keep me signed in**.

## Updates

The app checks for a new version once a day, downloads it in the background,
and installs it when you're not using the app. The menu bar icon disappears
for a moment while the app relaunches. To choose updates yourself, turn off
**Install Updates Automatically** in the menu; **Check for Updates…** checks
right away. Updates are verified with an Ed25519 signature and Apple's code
signature before they install (see [docs/RELEASING.md](docs/RELEASING.md)).

## Build from source

Needs Xcode or the Swift toolchain:

```sh
git clone https://github.com/lgibelli/hidemyemail-oneclick.git
cd hidemyemail-oneclick
make install        # builds, copies to /Applications and opens it
```

`make app` signs ad-hoc by default. macOS knows the app by its signature, and
an ad-hoc one changes with every build, so the Keychain asks again for access
to the saved session after each rebuild. If you have a signing certificate,
use it:

```sh
security find-identity -v -p codesigning
SIGN_IDENTITY="<identity hash or name>" make install
```

A build you make yourself doesn't auto-update to official releases: Sparkle
only accepts updates signed by the same team as the running app.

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
   It also saves the sign-in token and "trusted browser" token that the iCloud
   page sends to Apple (`/setup/ws/1/accountLogin`) as you sign in. It reads them
   from the iCloud page, not from the frame where you type your password.
   The web view keeps nothing on disk.
3. **Use.** Creating an address takes two calls to your account's mail-domain
   service, `/v1/hme/generate` then `/v1/hme/reserve`, carrying those cookies.
4. **Refresh.** iCloud sends a new session token with its responses. The app
   applies every `Set-Cookie` it receives and checks the session every 30
   minutes and on wake, so the session doesn't lapse for being idle.
5. **Renewal.** Apple still ends web sessions after a while, sometimes within
   hours. The app then sends the saved tokens to `accountLogin` to start a new
   session, without asking you.
6. **Expiry.** When Apple refuses the tokens too (they expire, and changing your
   password should revoke them), the menu shows **Sign In…** and you get a
   notification. The next sign-in may be shorter, because the app keeps Apple's
   "trusted browser" cookies.

To see how long sessions last and whether they were renewed:

```sh
log show --last 7d --predicate 'subsystem == "io.github.lgibelli.hidemyemail-oneclick"'
```

Passkey sign-in isn't available: macOS lets only approved web browsers use another
site's passkeys. The app hides the button. Use your email, password and a 2FA code.

## Limits

Apple limits how many addresses you can create (reported as about 5 per 30
minutes, and around 700 in total). If you hit the limit, the app tells you
to try again later. It does not work around the limit.

## Privacy

- Session cookies and renewal tokens stay in your login Keychain (item
  `hidemyemail-oneclick`). Like the cookies, the tokens give access to your
  iCloud web session; they are sent only to Apple.
- The app talks to Apple's iCloud servers, and to GitHub once a day for the
  update feed. It has no analytics or telemetry.
- The recent-addresses list and settings are stored in the app's preferences.
- **Sign Out** deletes the saved session from the Keychain.

## Development

```sh
swift build        # debug build
swift test         # unit tests (cookies, API client, session renewal, labels)
make run           # build the .app and open it
```

The code is in two parts:

- `Sources/OneClickCore`: cookie jar, iCloud client, session renewal and label logic, all unit-tested.
- `Sources/HideMyEmailOneClick`: the AppKit app: status menu, sign-in window,
  global hotkey, Keychain, browser-tab labels and Sparkle updates.

Releases: see [docs/RELEASING.md](docs/RELEASING.md).

## Disclaimer

This is an independent project. It is not affiliated with, endorsed by or
sponsored by Apple Inc. Apple, iCloud and Hide My Email are trademarks of Apple
Inc. It uses undocumented iCloud endpoints that Apple can change at any time.

## License

[GNU General Public License v3.0 or later](LICENSE).

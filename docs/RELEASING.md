# Releasing

Releases are built by `.github/workflows/release-signed.yml`: universal app,
Developer ID signed, notarized and stapled, zipped, with a signed Sparkle
appcast. Installed copies read the feed at
`https://github.com/lgibelli/hidemyemail-oneclick/releases/latest/download/appcast.xml`.

## Cutting a release

1. In `Resources/Info.plist`, bump `CFBundleShortVersionString` **and**
   `CFBundleVersion`. The build number is `major*10000 + minor*100 + patch`
   (0.2.0 is 200). Sparkle compares the build number, so it must keep growing;
   `scripts/release.sh` refuses a mismatch.
2. Add a `# HideMyEmail OneClick <version>` section to `docs/RELEASE-NOTES.md`.
   It becomes the update alert's notes and the GitHub release text.
3. Push a `release/<version>` branch, e.g. `git push origin HEAD:release/0.2.1`.

The job refuses to run for a version that is already released.

## How updates stay safe

The appcast is only a hint. Sparkle installs an update only if the archive
carries an Ed25519 signature from the private key matching `SUPublicEDKey` in
Info.plist, and the app inside is signed by the same team as the running one.
That key is this app's own (`generate_keys --account hidemyemail-oneclick`) and
exists in two places: the maintainer's login keychain and the
`SPARKLE_ED_PRIVATE_KEY` repository secret. Keep a copy somewhere durable:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account hidemyemail-oneclick -x ~/sparkle-hidemyemail-oneclick.key
```

## CI secrets

`scripts/set-ci-secrets.sh` sets everything the release job needs, from
`release.env` (copy `release.env.example`):

| Name | Kind | What |
| --- | --- | --- |
| `MACOS_CERT_P12_BASE64`, `MACOS_CERT_PASSWORD` | secret | Developer ID Application certificate and key |
| `APPLE_API_KEY_B64`, `APPLE_API_KEY_ID`, `APPLE_API_ISSUER` | secret | App Store Connect API key, for notarization |
| `SPARKLE_ED_PRIVATE_KEY` | secret | signs the appcast |
| `MACOS_SIGNING_IDENTITY`, `APPLE_TEAM_ID` | variable | the identity name and its team |

## Releasing from your Mac

With `release.env` filled in, `scripts/release.sh` does the same as CI and
leaves the zip and `appcast.xml` in `dist/`. It reads the Sparkle key from the
login keychain.

## Testing an update

Sparkle installs only into a writable location, so put a release build in
`/Applications` first. To make it check a few seconds after launch:

```sh
defaults write io.github.lgibelli.hidemyemail-oneclick SULastCheckTime -date "$(date -v-1d -v+30S)"
```

Sparkle logs to the unified log under `org.sparkle-project.Sparkle`.

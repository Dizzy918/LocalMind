# Distributing LocalMind

How releases are built and how to install them.

## Installing a release

### From the DMG

1. Download `LocalMind.dmg` from the [Releases page](https://github.com/Dizzy918/LocalMind/releases).
2. Open it and drag **LocalMind** to **Applications**.
3. Launch it.
   - **Signed & notarized builds** (official releases) open normally.
   - **Ad-hoc builds** (forks without an Apple Developer account) are blocked by Gatekeeper on first launch. Right-click the app → **Open** → **Open**, once. After that it launches normally. Shortcuts lists LocalMind's actions but can't run them ("couldn't communicate with the app"): macOS only lets it talk to apps signed by a team.

Every release also ships a `LocalMind.dmg.sha256` — verify with:

```bash
shasum -a 256 -c LocalMind.dmg.sha256
```

### With Homebrew

Once you've published a tap (see below):

```bash
brew install --cask <your-tap>/localmind
```

## Cutting a release

Releases are built by [`.github/workflows/release.yml`](../.github/workflows/release.yml), triggered by pushing a `v*` tag:

```bash
git tag v1.0.0
git push origin v1.0.0
```

The workflow archives the app, packages a DMG, creates a GitHub Release, and attaches the DMG plus its checksum. The release notes are the `## <version>` section of [`CHANGELOG.md`](../CHANGELOG.md) (e.g. `## 1.0.0 — 2026-12-15` for `v1.0.0`), so date that section before tagging.

The tag sets the app's version: `v1.2.3` ships as version 1.2.3, and the build number is the workflow's run number, so each release counts as newer to Sparkle without editing the project. Version 1.0 build 1 in the project is only what local builds show.

The workflow stops before building if the Sparkle keys don't line up: a `SUPublicEDKey` in `Config/Info.plist` without the `SPARKLE_ED_PRIVATE_KEY` secret, or a signed release with no `SUPublicEDKey`. You can also run it manually from the Actions tab (**workflow_dispatch**) with a tag that's already pushed: it builds that tag and publishes the release on it.

### Signing & notarization (optional but recommended)

If these repository secrets are set, the release is signed with your Developer ID and notarized so it opens without the Gatekeeper prompt. If they're absent, the workflow automatically falls back to an ad-hoc-signed DMG, so a tag always produces an installable artifact.

| Secret | What it is |
|--------|-----------|
| `MAC_DEVELOPER_ID_P12_BASE64` | Your "Developer ID Application" certificate exported as `.p12`, base64-encoded (`base64 -i cert.p12 \| pbcopy`) |
| `MAC_DEVELOPER_ID_P12_PASSWORD` | Password you set when exporting the `.p12` |
| `KEYCHAIN_PASSWORD` | Any string — a throwaway password for the temporary CI keychain |
| `APPLE_TEAM_ID` | Your 10-character Apple Developer Team ID |
| `NOTARY_APPLE_ID` | The Apple ID email used for notarization |
| `NOTARY_APP_PASSWORD` | An [app-specific password](https://support.apple.com/en-us/102654) for that Apple ID |
| `SPARKLE_ED_PRIVATE_KEY` | (Optional) Sparkle EdDSA private key for signing appcast entries — see below |

### Sign in with Apple

Sign in with Apple is a restricted entitlement: a build has it only when it's signed with a provisioning profile that grants it, and an app that claims it without one is killed at launch. So `LocalMind/LocalMind.entitlements`, which asks for it, isn't wired into the build, and the sign-in screen shows the Apple button only in a build that carries the entitlement. Everyone else signs in with email or as a guest, which is just as local. To ship it:

1. In the Apple Developer portal, turn on Sign in with Apple for the App ID `RS.LocalAIHelper`.
2. Create a Developer ID provisioning profile for that App ID.
3. Set the app target's `CODE_SIGN_ENTITLEMENTS` to `LocalMind/LocalMind.entitlements`.
4. In `release.yml`, install the profile and pass `PROVISIONING_PROFILE_SPECIFIER` to the archive step.

Personal (free) teams can't have the capability, so step 3 on its own stops the project building for anyone without a paid account.

### Auto-updates (Sparkle)

The app checks `https://github.com/Dizzy918/LocalMind/releases/latest/download/appcast.xml` for updates (`SUFeedURL` in `Config/Info.plist`); the release workflow generates and attaches that appcast automatically, so in-app updates work as soon as two consecutive releases exist. Sparkle asks the user before enabling automatic checks, and a manual check lives under **LocalMind → Check for Updates…**

EdDSA signing is set up: `SUPublicEDKey` is in `Config/Info.plist`, and the private key lives in the maintainer's login Keychain (account `LocalMind`) and in the `SPARKLE_ED_PRIVATE_KEY` repository secret. **Back the key up** (`./bin/generate_keys --account LocalMind -x key.txt` into a password manager): if it is lost, no installed copy can ever be updated again.

To set it up from scratch (a fork, or after rotating the key):

1. Download a [Sparkle release](https://github.com/sparkle-project/Sparkle/releases) and run `./bin/generate_keys` once. It prints a public key and stores the private key in your keychain.
2. Put the public key into `Config/Info.plist` as `SUPublicEDKey`.
3. Export the private key (`./bin/generate_keys -x key.txt`) and add its contents as the `SPARKLE_ED_PRIVATE_KEY` repository secret. Delete `key.txt`.

## Publishing a Homebrew cask

1. Create a public repo named **`homebrew-localmind`** (the `homebrew-` prefix is what makes it a tap).
2. Copy [`Casks/localmind.rb`](../Casks/localmind.rb) into it at `Casks/localmind.rb`.
3. After each release, update `version` and `sha256`: the release run's summary on the Actions tab prints both lines, ready to paste.
4. Users install with `brew install --cask <you>/localmind/localmind`.

## Continuous integration

[`.github/workflows/build.yml`](../.github/workflows/build.yml) builds the app and runs the unit test suite on every push and PR to `main`. The UI smoke tests (`LocalMindUITests`) run in a job of their own, where a failing test gets one retry before it fails the build, since driving a real window on hosted runners can be flaky. That job also launches the built app the ordinary way and checks that it opens a window. Run them locally before a release too:

```bash
xcodebuild test -project LocalMind.xcodeproj -scheme LocalMind -destination 'platform=macOS'
```

# Building ShutterKey

Use macOS 14 or later and Apple Command Line Tools with Swift 6. The app uses system frameworks only.

```sh
git clone https://github.com/wastrel-g/ShutterKey.git
cd ShutterKey
make test
make install
open "$HOME/Applications/ShutterKey.app"
```

Local builds target the current CPU. The default installation directory is `~/Applications`. The installer refuses to overwrite an existing app. To update a source build, quit ShutterKey and replace the previous copy with `build/ShutterKey.app`. Keep the camera profile installed.

## Checks

| Command | Coverage |
| --- | --- |
| `make lint` | Swift formatting and lint rules |
| `make test` | Both languages, camera state, login consent, simulated authentication and profile removal, update transitions, deadlines and code signatures |
| `make test-menu` | Local keyboard and mouse events in a live status menu, focus, layout stability, progress animation and reduced motion |
| `make test-update` | Disposable app bundles, invalid resources, overlapping replacements, early exit, timeout, rollback and recovery in another process |
| `make package` | Universal ZIP and DMG with Finder layout checks |
| `make test-package` | Final archive comparison and fixtures with stale versions, mismatched profiles and different app contents |
| `make check-release` | Published manifest, update signature, all checksums, architectures and app contents in both archives |
| `make preview MODE=locked` | Interactive menu with simulated data |
| `make docs` | Render the README headers and menu previews |

The standard tests use disposable preferences and do not install profiles, change login items or request video. Use an idle graphical session for menu tests, relaunch tests and previews. The test harness posts events only to its own process. The [workflow](../.github/workflows/checks.yml) runs tests on Apple Silicon and Intel, builds both slices and checks the published files. Select the desktop suite on a manual run to test menu clicks and relaunches. Only on GitHub-hosted virtual displays, the mouse tests also position the pointer over each icon. Local tests leave the pointer in place.

Preview modes include `free`, `active`, `warning`, `unknown`, `checking`, `confirmed`, `visible`, `unverified`, `lost`, `pending`, `expired`, `removing`, `delayed`, `managed`, `login`, `authorizing`, `locked-id`, `searching`, `current`, `available`, `long`, `downloading`, `verifying`, `waiting`, `installing`, `offline`, `failed` and `recovery`.

### Device tests

Use a dedicated Mac for profile installation and removal. Check Open at Login separately. Test enrollment, Touch ID lockout, user cancellation and administrator cancellation. Repeat with an active call, a virtual input, external cameras and an output-only video device. Check wake, session changes and the menu with VoiceOver. Record the OS build, architecture and language.

Run `make check-camera` only with an existing enforced restriction. A separate client checks AVFoundation, Core Media I/O and WebKit. It requests video from a local page without recording. Exit status 0 means the tested clients saw no camera or stream, 1 means a device or stream was available and 2 means the check was inconclusive.

## Camera state

The menu process observes managed preferences and video inputs. Camera drivers run off the main thread. The policy watchdog runs every 30 seconds. A confirmation expires after two minutes. Wake, session changes and explicit rechecks invalidate the prior result.

Core Media I/O can keep reporting old devices after a profile change. A fresh copy of the executable runs with `--verify-camera` before AppKit starts. It requires the managed Boolean restriction before and after reading the inventory. Both processes count video inputs, ignore confirmed output-only devices and reject unknown stream directions. The helper opens no capture session.

An enforced restriction alone cannot identify its owner. ShutterKey only offers removal for a single matching manual device profile. It checks the policy, camera state and profile identity before authentication and checks again before invoking the fixed administrator command. A pending installation survives restart. Its eight-minute reminder cannot authorize an update.

## In-app updates

The signed manifest binds the bundle identifier, archive name, version, byte count and SHA-256 digest. The client verifies its Ed25519 signature with the public key in `Info.plist`. The ZIP URL comes from the validated version. The updater restricts redirects to HTTPS on GitHub and its release asset hosts. A manual offer is refreshed after the menu closes or after five minutes. Changing the offer requires a new selection.

Before exchange, the installer validates the code seal, version, build, architecture, minimum operating system, future update key and both profile resources. It holds an exclusive lock on the installation directory. The private sibling directory `.ShutterKey.app.update` stores a journal and the other copy on the same volume. A transaction ID selects a directory inside it. The journal cannot supply an arbitrary installation path.

The new process signals readiness after the menu and camera monitor start. The old process checks the new PID and bundle identities before committing. A timeout or early failure starts rollback only when the installed and staged identities still match. If either copy changed, the app leaves both in place. Recovery checks the identities and code signatures again after owner authentication. The restored app retires the journal after launch.

## Distribution

1. Increment both version fields in [Info.plist](../Resources/Info.plist). Run `make lint`, `make test`, `make test-menu` and `make test-update`.
2. Run `make package` for an ad hoc build. Packaging uses Python 3 and pip to fetch two [pinned packages](../Tools/installer-requirements.txt) into a temporary directory for the Finder layout. Python does not ship with the app.
3. For an Apple-notarized build, use `make notarized-package SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE="…"` with an existing [Developer ID Application certificate](https://developer.apple.com/help/account/certificates/create-developer-id-certificates) and a local [notarytool keychain profile](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow). The packaging tool submits and staples the app before producing the final ZIP, then submits and staples the signed DMG. Verify the first launch from Applications in a clean account.
4. Run `make test-package`. For notarized artifacts set `RELEASE_MODE=notarized` on this and the following checks. This adds ticket, Gatekeeper and distribution policy checks.
5. On the publisher's Mac, run `make sign-update`. It validates the final archives before accessing the signing key, signs the manifest and refreshes the checksums. Rebuild and sign again if any release artifact changes.
6. Create a draft release tagged `vMAJOR.MINOR.PATCH`. Attach `ShutterKey.dmg`, `ShutterKey.zip`, `ShutterKey.update.json` and `SHA256SUMS` from `build/dist`. Publish after checking the draft. Run `make check-release` to validate the public downloads.

Building, installing and testing require no access to the publisher's private key. A fork needs its own release URLs and signing key. Run `make create-release-key` once for a new project and put only the printed public key in `ShutterKeyUpdatePublicKey`. The private key stays in the macOS login keychain. Existing clients require a transition update signed with the previous key to accept a replacement.

To verify a set of downloaded files locally, place all four in the same directory and run `shasum -a 256 -c SHA256SUMS`.

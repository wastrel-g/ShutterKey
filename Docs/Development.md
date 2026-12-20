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

## Tests

| Command | Coverage |
| --- | --- |
| `make test` | Both languages, menu actions, authentication, cancellation, profile validation, release metadata and signature checks on temporary copies |
| `make lint` | Swift formatting and lint rules |
| `make preview MODE=locked` | Interactive menu with no active commands. Other modes are `free`, `pending`, `busy`, `lost`, `checking` and `unverified` |
| `make docs` | Render the README headers and menu previews |
| `make check-camera` | Check an existing restriction with a separate AVFoundation, Core Media I/O and WebKit client |
| `make test-menu` | Open a temporary menu on an idle desktop and confirm the update row changes in place |
| `make test-update` | Replace and relaunch disposable apps, including failed launches and invalid archives |
| `make check-release` | Verify the public update manifest, version, ZIP size and SHA-256 digest |

The default tests use simulated authentication and profile removal. They do not install profiles, change login items or request video access. The optional camera check requires a managed camera restriction. It requests video from a local page without recording. It exits with 0 when the tested clients see no camera or stream, 1 when a device or stream is available and 2 when the check is inconclusive.

## Profile changes

Core Media I/O can keep reporting devices that were visible when a process started. When macOS enforces the restriction, ShutterKey invokes its own executable with `--verify-camera` to read the current policy and device count before starting AppKit. The process opens no capture session. A missing result, a timeout or a visible device leaves the block unconfirmed.

The menu tests simulate installation while the original process still sees an idle camera. On a restricted Mac they also run the bundled executable against the actual policy. The open menu must offer only a status check until it is reopened with a confirmed block.

## In-app updates

The app fetches `ShutterKey.update.json` from the latest stable release on GitHub. It verifies the Ed25519 signature with the public key in `Info.plist`. The signed data includes the bundle identifier, archive name, version, size and SHA-256 digest. The archive URL is built from the validated version. The updater accepts HTTPS connections to GitHub and its release asset hosts.

The archive must match the signed size and digest before extraction. ShutterKey checks the app identifier, executable, version, build number, minimum macOS version and code signature. It exchanges the bundles on the same volume and asks Launch Services to open the new copy. The old process exits only after the new instance finishes launching. A launch failure triggers a rollback. This requires write access to the installation directory.

Automatic checks are opt-in. The app checks when enabled, then daily, with an earlier retry after a network error. Turning the setting off cancels scheduled checks and background downloads. Authentication and profile setup take precedence over restarting.

## Distribution

Run `make package` on macOS with Python 3 and pip. The packaging script fetches two [pinned packages](../Tools/installer-requirements.txt) into a temporary directory to set up the Finder view. No Python code ships inside the app.

The command builds both architectures, verifies the app extracted from each archive and writes `ShutterKey.dmg`, `ShutterKey.zip` and `SHA256SUMS` to `build/dist`. The default signature is ad hoc. Developer ID signing accepts `SIGN_IDENTITY` as a make variable. [Notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) is separate. If the artifacts change after signing or stapling, regenerate the checksums.

The release signing key belongs to the publisher. Building, installing and testing do not require access to this key. The signing tool uses the macOS login keychain. A fork needs its own release URLs and signing key. Run `make create-release-key` once for a new project and put only the printed public key in `ShutterKeyUpdatePublicKey`. Keep the private key secure. Losing it prevents existing installations from accepting further in-app updates.

For a release, increment both version fields in [Info.plist](../Resources/Info.plist). Run `make lint`, `make test-menu`, `make test-update` and `make package`. Run `make sign-update` on the publisher's Mac after all archives are final. This signs the update manifest and refreshes the checksums. Create a GitHub release with a tag in the form `vMAJOR.MINOR.PATCH`. Upload `ShutterKey.dmg`, `ShutterKey.zip`, `ShutterKey.update.json` and `SHA256SUMS` before publishing. Run `make check-release` after publication.

Verify downloads from the directory containing all four files.

```sh
shasum -a 256 -c SHA256SUMS
```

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
| `make check-release` | Compare the local version with the latest public GitHub release |

The default tests use simulated authentication and profile removal. They do not install profiles, change login items or request video access. The optional camera check requires a managed camera restriction. It requests video from a local page without recording. It exits with 0 when the tested clients see no camera or stream, 1 when a device or stream is available and 2 when the check is inconclusive.

## Profile changes

Core Media I/O can keep reporting devices that were visible when a process started. When macOS enforces the restriction, ShutterKey invokes its own executable with `--verify-camera` to read the current policy and device count before starting AppKit. The process opens no capture session. A missing result, a timeout or a visible device leaves the block unconfirmed.

The menu tests simulate installation while the original process still sees an idle camera. On a restricted Mac they also run the bundled executable against the actual policy. The open menu must offer only a status check until it is reopened with a confirmed block.

## Distribution

Run `make package` on macOS with Python 3 and pip. The packaging script fetches two [pinned packages](../Tools/installer-requirements.txt) into a temporary directory to set up the Finder view. No Python code ships inside the app.

The command builds both architectures, verifies the app extracted from each archive and writes `ShutterKey.dmg`, `ShutterKey.zip` and `SHA256SUMS` to `build/dist`. The default signature is ad hoc. Developer ID signing accepts `SIGN_IDENTITY` as a make variable. [Notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) is separate. If the artifacts change after signing or stapling, regenerate the checksums.

For a new release, increment both version fields in [Info.plist](../Resources/Info.plist), run the tests and rebuild the archives. Create a GitHub release with a tag in the form `vMAJOR.MINOR.PATCH`. Attach all three files before publishing. The in-app check reads the latest stable release and looks for an uploaded asset named `ShutterKey.dmg`. It never runs downloaded code.

Verify a download from the directory containing both archives and the checksum file.

```sh
shasum -a 256 -c SHA256SUMS
```

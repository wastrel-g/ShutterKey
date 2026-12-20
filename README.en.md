<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/header-dark.png">
    <img src="Docs/header-light.png" alt="ShutterKey" width="864">
  </picture>
</p>

<p align="center">
  <strong>Block camera access from the macOS menu bar</strong><br>
  macOS 14 or later &nbsp; / &nbsp; Apple Silicon and Intel
</p>

<p align="center">
  <a href="https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.dmg"><strong>Download for Mac</strong></a>
  &nbsp;&nbsp; <a href="https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.zip">ZIP</a>
  &nbsp;&nbsp; <a href="https://github.com/wastrel-g/ShutterKey/releases">Releases</a>
  &nbsp;&nbsp; <a href="README.md">Русский</a>
</p>

<p align="center">
  <img src="Docs/menu-en-light.png" alt="Camera blocked. Select the top row to restore access." width="350">
  <img src="Docs/menu-en-dark.png" alt="Camera block off. Select the top row to install the profile." width="350">
</p>

ShutterKey manages a system camera restriction for everyone who uses your Mac. It runs in the menu bar without requesting camera or microphone access, capturing frames or installing a virtual camera.

## Installation

1. Open [ShutterKey.dmg](https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.dmg), drag ShutterKey into Applications, then launch it from there.
2. End any video calls. Click the red ring in the menu bar and choose **Install Profile…**. You can click the camera icon or the text.
3. In System Settings, double-click **ShutterKey** under Downloaded. Review the single camera restriction and [install the profile](https://support.apple.com/guide/mac-help/mh35561/mac) with administrator approval.
4. Wait for **Camera blocked**. No additional click is needed. To start ShutterKey when you sign in, select Open at Login separately.

**Each time you block the camera again, macOS requires you to reinstall the profile.** The [profile](Resources/ShutterKey-Camera-en.mobileconfig) sets only `allowCamera = false`. Apple has [deprecated support for this restriction on unsupervised devices](https://github.com/apple/device-management/blob/release/mdm/profiles/com.apple.applicationaccess.yaml#L720-L743). A Mac administrator can remove it outside the app.

The app is ad hoc signed and has not been notarized by Apple. Gatekeeper may block the first launch. Read [Apple's guidance](https://support.apple.com/102445) or [build from source](Docs/Development.md).

## Controls

| Icon | Status |
| --- | --- |
| ⏻ | macOS enforces the restriction and a separate check found no video inputs. |
| Red ring | The system restriction is off. Individual camera permissions still apply. |
| Clock | A check or profile removal is in progress. |
| Filled camera | A video input is in use. |
| Warning | The restriction changed or could not be verified. Open the menu for details. |

You can switch to camera icons in Settings. Click or right-click the menu bar icon to open the menu. If a shortcut is available, the tooltip tells you what **Option-click (⌥)** will do. Use the arrow keys to select a row, Return or Space to activate it and Escape to close the menu.

To restore access, choose **Unblock Camera…**. ShutterKey requires a fingerprint when Touch ID is set up. Otherwise, it uses system authentication. macOS may also ask for administrator approval. If verification finishes while you have the menu open, reopen it to unblock the camera.

### If setup is incomplete

- Select **Resume Installation** to return to System Settings. If the profile has disappeared from Downloaded, choose **Open Profile Again**. **Stop Waiting** ends the pending setup in ShutterKey and leaves any installed profile in place.
- If the camera is active, end the video call first. Select **Check Camera Again**. The check keeps the profile in place and never asks for a password.
- If verification continues to fail, open **Settings → Profiles…** and check for a single ShutterKey profile. Contact your administrator if your organization manages the restriction.

## Updates

Choose **Check for Updates**, then **Update to…**. ShutterKey verifies the signed update, installs it and restarts. The camera profile stays installed. Before replacement begins you can cancel the download or select Install Later if ShutterKey is waiting for setup to finish.

Enable **Settings → Update Automatically** to check immediately and once a day while ShutterKey is running. By default, the app contacts GitHub only at your request. Updating requires write access to the folder containing the app. If access is restricted, use the Applications folder in your home directory.

If the new version fails to launch, ShutterKey tries to restore the previous version. If rollback fails, choose **Show Backup in Finder**. **Restore Previous Version…** is available when both copies match the recorded update. Authenticate, quit and reopen ShutterKey. If another version has been installed in the meantime, keep both copies and check the version in Applications.

**Upgrading from 0.5.2 or earlier.** Download the [DMG](https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.dmg), quit ShutterKey, replace the copy in Applications and launch the new app. Leave the camera profile installed.

## Uninstall

**Quitting ShutterKey or removing the app leaves the system profile in place.** Unblock the camera first if you want to restore access. If the app is already gone or verification never finishes, locate your ShutterKey profile in System Settings.

- [macOS 14](https://support.apple.com/guide/mac-help/mh35561/14.0/mac/14.0) · Privacy & Security → Profiles.
- [macOS 15 and later](https://support.apple.com/guide/mac-help/mh35561/mac) · General → Device Management.

Remove only the ShutterKey profile you installed. Apps with camera permission can regain access once the restriction is removed. Contact your administrator about managed profiles.

Uncheck **Open at Login**. If registration is pending, click **Open at Login Pending** to withdraw the request. Authenticate to confirm the change, quit from the menu, then move ShutterKey to the Trash.

<p align="center"><a href="LICENSE">MIT</a> &nbsp;&nbsp; <strong>Created by wstrl</strong></p>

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
  <img src="Docs/menu-en-light.png" alt="Camera blocked. Select the blue camera to unblock it." width="310">
  <img src="Docs/menu-en-dark.png" alt="Camera block off. Select the top row to set up protection." width="310">
</p>

ShutterKey uses a configuration profile to block camera access for all users on a Mac. The restriction stays in place when you quit the app. If you have Touch ID set up, ShutterKey asks for a fingerprint to remove the restriction. **Each time you block the camera again, macOS requires you to reinstall the profile.**

## Installation

1. Open [ShutterKey.dmg](https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.dmg), drag ShutterKey into Applications, then launch it from there.
2. End any video calls. Click the red ring in the menu bar, then the camera icon. You can also click the text in the top row or press Return.
3. ShutterKey opens System Settings. Double-click **ShutterKey** under Downloaded. Review the single camera restriction and [install the profile](https://support.apple.com/guide/mac-help/mh35561/mac) with administrator approval.

**Installing the profile turns on the camera block.** Wait for the ⏻ icon. No additional click is needed.

The app is ad hoc signed and has not been notarized by Apple. Gatekeeper may block the first launch. Read [Apple's guidance](https://support.apple.com/102445) or [build from source](Docs/Development.md).

## Controls

After setup, right-click or **Option-click (⌥)** the menu bar icon to run the top row's action directly. Click normally to open the menu.

| Icon | Status |
| --- | --- |
| ⏻ | macOS enforces the camera restriction and reports no video devices. To restore access, open the menu and choose Unblock Camera. |
| Red ring | The camera block is off or unverified. Open the menu for details. |

After installation, ShutterKey checks the device list in a separate process. If the check fails, choose **Check again**. This keeps the profile in place and never asks for a password.

If you close System Settings before installing, click the top row to return. If the profile has disappeared from Downloaded, choose **Open Profile Again**.

On macOS 15 and later, open General → Device Management in System Settings. On [macOS 14](https://support.apple.com/guide/mac-help/mh35561/14.0/mac/14.0), open Privacy & Security → Profiles.

If no fingerprints are enrolled, ShutterKey uses system authentication. macOS may also ask for administrator approval to remove the profile. Quitting the app or turning off Open at Login from the menu requires authentication.

ShutterKey never requests video or microphone access, captures frames, or adds a virtual camera. The [profile](Resources/ShutterKey-Camera-en.mobileconfig) sets only `allowCamera = false`. A Mac administrator can remove it outside the app. Apple has deprecated [this restriction](https://developer.apple.com/documentation/devicemanagement/restrictions) on unsupervised devices.

## Updates

Choose **Check for Updates**. The menu stays open while the icon spins. If an update is available, choose **Update to…**. ShutterKey downloads the update, verifies the signature and restarts. The camera profile stays installed.

Enable **Settings → Update Automatically** to install new releases hands-free. ShutterKey checks GitHub when you enable the setting and once a day while the app is running. This setting is off by default. With it turned off, ShutterKey contacts GitHub only at your request.

Updating requires write access to the folder containing the app. If access is restricted, move ShutterKey into the Applications folder in your home directory.

**Upgrading from 0.5.2 or earlier.** Download the [DMG](https://github.com/wastrel-g/ShutterKey/releases/latest/download/ShutterKey.dmg), quit ShutterKey from the menu, replace the copy in Applications and launch the new app. Leave the camera profile installed. Future updates run inside ShutterKey.

## Uninstall

Unblock the camera, turn off Open at Login, quit ShutterKey, and move it to the Trash. If the app is already gone, remove the ShutterKey profile in Device Management.

<p align="center"><a href="LICENSE">MIT</a> &nbsp;&nbsp; <strong>Created by wstrl</strong></p>

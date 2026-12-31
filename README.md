# Cupkeeper

**Keep your MacBook awake with the lid closed.**

Cupkeeper is a small, native macOS menu-bar app that stops your Mac from sleeping, even when you close the lid. Downloads, builds, servers and remote sessions keep running, with no external display, keyboard or power adapter needed.

Tools like `caffeinate` stop a Mac from sleeping when it's idle, but it still sleeps when you close the lid. Cupkeeper covers both. While the lid is open, it also keeps the display on.

## Install

Requires macOS 13 or later, on Apple silicon or Intel.

1. Download `Cupkeeper-<version>.dmg` from the [latest release](https://github.com/stbestichhh/cupkeeper/releases/latest).
2. Open it and drag **Cupkeeper** to **Applications**.
3. Open Cupkeeper. macOS will block it the first time, because the app isn't signed with an Apple Developer ID or notarized by Apple.
4. Go to **System Settings > Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to Cupkeeper. The button is available for about an hour after you try to open the app.

Apple can't vouch for an app that isn't notarized, so only do this if you trust this repository. To check that your download matches the release, compare its checksum with the `.sha256` file published next to it:

```sh
shasum -a 256 ~/Downloads/Cupkeeper-*.dmg
```

You can also [build it yourself](#build-from-source).

## Use

- **Left-click** the cup for **Enable**, **Disable**, helper installation and **Exit**.
- **Right-click** or Control-click to toggle sleep prevention.

The cup is bright while sleep prevention is on and dimmed while it is off.

To keep working with the lid closed, turn sleep prevention on and close the lid. The built-in display turns off, but the Mac keeps running.

A Mac that is awake with its lid closed still uses battery and gives off heat, so keep it plugged in for long jobs and never put it in a bag while sleep prevention is on.

Exiting Cupkeeper turns sleep prevention off. If that fails, it reports the problem and lets you keep the app open or quit anyway. A forced quit or crash can't turn it off; open Cupkeeper again and choose **Disable**, or run `sudo pmset -a disablesleep 0`.

## Uninstall

Choose **Uninstall Privileged Helper…** from the menu, then exit Cupkeeper and move it to the Trash. If you delete the app first, the helper stays installed.

## How it works

Changing the system sleep setting needs administrator rights. The first time you change it, Cupkeeper asks for an administrator password and installs a small launchd helper that runs `pmset -a disablesleep`. Later changes don't ask again. The helper accepts only enable, disable and status requests, and only from accounts that an administrator has approved. Each other account on the Mac is asked once, the first time it changes the setting.

`disablesleep` is the setting that keeps the Mac awake with the lid closed. It doesn't cover the display, so while sleep prevention is on, Cupkeeper also holds a macOS power assertion that stops the display from sleeping when idle. macOS releases it when the app exits, even after a crash.

Before installing the helper, Cupkeeper checks it against checksums linked into the app at build time. This catches a swapped helper, but not a replaced app, so only install Cupkeeper from this repository's releases or from a copy you built yourself.

## Build from source

Requires the Swift toolchain that ships with Xcode.

```sh
./build-app.sh
open build/Cupkeeper.app
```

`./make-dmg.sh` builds the app and packages it as `build/Cupkeeper-<version>.dmg`, with a checksum file next to it. The version comes from `Resources/Info.plist`.

## License

[MIT](LICENSE)

# Cupkeeper

Cupkeeper is a small, native macOS menu-bar app that keeps your Mac and its display awake.

## Build and launch

Requires macOS 13 or later and the Swift toolchain that ships with Xcode. The app and helper are built for both Apple silicon and Intel Macs.

```sh
./build-app.sh
open build/Cupkeeper.app
```

Left-click the cup for **Enable**, **Disable**, helper installation, and **Exit**. Right-click toggles the current state. The first state change installs a small privileged launchd helper and asks macOS for administrator authorization. Later state changes use the helper to run the matching `pmset -a disablesleep` command without another prompt. The helper accepts only enable, disable, and status requests, and only from accounts that an administrator has approved. Each other account on the Mac is asked once, the first time it changes the setting. The cup is filled while sleep prevention is on and dimmed while it is off.

`disablesleep` only covers the system, so while sleep prevention is on, Cupkeeper also holds a macOS power assertion that stops the display from sleeping when idle. macOS releases it when the app exits, even after a crash.

Before installing the helper, Cupkeeper checks it against checksums that `build-app.sh` links into the app. This catches a swapped helper, but not a replaced app: the build isn't signed with a Developer ID, so only install the helper from a copy you built yourself.

The app reads the current setting at launch. On a normal exit, Cupkeeper turns sleep prevention off first; if that fails, it reports the problem and lets you keep the app open or quit anyway. A forced quit or crash cannot run the exit reset. Uninstall the helper from Cupkeeper before deleting the app.

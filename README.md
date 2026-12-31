# Cupkeeper

Cupkeeper is a small, native macOS menu-bar app for toggling `disablesleep`.

## Build and launch

Requires macOS 13 or later and the Swift toolchain that ships with Xcode. The app and helper are built for both Apple silicon and Intel Macs.

```sh
./build-app.sh
open build/Cupkeeper.app
```

Left-click the cup for **Enable**, **Disable**, helper installation, and **Exit**. Right-click toggles the current state. The first state change installs a small privileged launchd helper and asks macOS for administrator authorization. Later state changes use the helper to run the matching `pmset -a disablesleep` command without another prompt. The helper accepts only enable, disable, and status requests. The cup is filled while sleep prevention is on and dimmed while it is off.

The app reads the current setting at launch. On a normal exit, Cupkeeper asks the helper to turn sleep prevention off first; if that reset fails, the app stays open and reports the problem. A forced quit or crash cannot run the exit reset. Uninstall the helper from Cupkeeper before deleting the app.

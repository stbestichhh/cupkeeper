import AppKit
import Foundation
import Darwin
import MachO

private let installedHelperPath = "/Library/PrivilegedHelperTools/app.cupkeeper.helper"
private let installedDaemonPath = "/Library/LaunchDaemons/app.cupkeeper.helper.plist"
private let helperSocketPath = "/var/run/cupkeeper.sock"

private enum SleepState {
    case enabled
    case disabled
    case unknown
}

private struct HelperError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Reads the live setting from pmset. This blocks, so call it off the main thread.
private func readSleepState() -> SleepState {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    process.arguments = ["-g"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return .unknown }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return .unknown }
    return parseSleepState(String(decoding: data, as: UTF8.self))
}

/// pmset leaves out the SleepDisabled line until the setting is first changed, so no line means off.
private func parseSleepState(_ text: String) -> SleepState {
    for line in text.split(whereSeparator: \.isNewline) {
        let parts = line.split(whereSeparator: \.isWhitespace)
        if parts.first == "SleepDisabled" { return parts.dropFirst().first == "1" ? .enabled : .disabled }
    }
    return .disabled
}

/// Runs `work` on the main thread, even while earlier work is waiting in an alert or in AppKit's quit loop.
/// DispatchQueue.main would hold it back until that earlier work returned.
private func onMain(_ work: @escaping () -> Void) {
    RunLoop.main.perform(inModes: [.common], block: work)
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

private enum HelperRequest: Character {
    case ping = "P", enable = "1", disable = "0"
}

private enum HelperReply {
    case done, failed, unreachable, timedOut
}

/// Sends one request to the installed helper and waits for its answer. This blocks, so call it off the main thread.
private func sendToHelper(_ request: HelperRequest, timeout seconds: Int) -> HelperReply {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return .unreachable }
    defer { close(fd) }
    var noSignal: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout.size(ofValue: noSignal)))
    var timeout = timeval(tv_sec: seconds, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: helperSocketPath.utf8) }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    var byte = request.rawValue.asciiValue!
    guard connected == 0, write(fd, &byte, 1) == 1 else { return .unreachable }
    var reply: UInt8 = 0
    let count = read(fd, &reply, 1)
    if count < 0, errno == EAGAIN { return .timedOut }
    guard count == 1 else { return .unreachable }
    return reply == UInt8(ascii: "1") ? .done : .failed
}

private func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// SHA-256 sums of the bundled helper and its launchd plist. build-app.sh links them into this binary.
private func bundledChecksums() -> (helper: String, launchDaemon: String)? {
    let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
    var size: UInt = 0
    guard let bytes = getsectiondata(header, "__TEXT", "__helper_sums", &size) else { return nil }
    let sums = String(decoding: UnsafeBufferPointer(start: bytes, count: Int(size)), as: UTF8.self).split(separator: "\n")
    guard sums.count == 2, sums.allSatisfy({ $0.count == 64 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
    return (String(sums[0]), String(sums[1]))
}

/// Accounts that may use the helper: the ones already approved, plus this one.
private func approvedUsers() -> [uid_t] {
    let plist = FileManager.default.contents(atPath: installedDaemonPath)
        .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
    let arguments = plist?["ProgramArguments"] as? [String] ?? []
    return Set(arguments.dropFirst(2).compactMap { uid_t($0) } + [getuid()]).sorted()
}

/// The app bundle is writable by the user, so the files are copied into a root-only directory
/// and checked there, where nothing running as the user can swap them.
private func installScript(helper: String, launchDaemon: String, checksums: (helper: String, launchDaemon: String), users: [uid_t]) -> String {
    let arguments = [installedHelperPath, "--daemon"] + users.map(String.init)
    let argumentsJSON = "[" + arguments.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    return """
    set -e
    fail() { echo "$1" >&2; exit 1; }
    checksum() { /usr/bin/env -i /usr/bin/shasum -a 256 < "$1" | /usr/bin/cut -c 1-64; }
    tools=/Library/PrivilegedHelperTools
    [ -d "$tools" ] || /usr/bin/install -d -o root -g wheel -m 1755 "$tools"
    staging=$(/usr/bin/mktemp -d "$tools/.cupkeeper.XXXXXX")
    trap '/bin/rm -rf "$staging"' EXIT
    /usr/bin/install -o root -g wheel -m 755 \(shellQuote(helper)) "$staging/helper"
    /usr/bin/install -o root -g wheel -m 644 \(shellQuote(launchDaemon)) "$staging/daemon.plist"
    [ "$(checksum "$staging/helper")" = \(checksums.helper) ] || fail "The bundled helper was changed after Cupkeeper was built, so it was not installed."
    [ "$(checksum "$staging/daemon.plist")" = \(checksums.launchDaemon) ] || fail "The bundled helper settings were changed after Cupkeeper was built, so the helper was not installed."
    /usr/bin/plutil -replace ProgramArguments -json '\(argumentsJSON)' "$staging/daemon.plist"
    service=system/app.cupkeeper.helper
    /bin/launchctl bootout "$service" >/dev/null 2>&1 || true
    # bootout can return before the old helper is gone, and bootstrap fails until it is.
    tries=0
    while /bin/launchctl print "$service" >/dev/null 2>&1; do
        tries=$((tries + 1))
        [ "$tries" -lt 40 ] || fail "The previous helper is still shutting down. Try again in a moment."
        /bin/sleep 0.25
    done
    /bin/mv -f "$staging/helper" \(installedHelperPath)
    /usr/bin/install -o root -g wheel -m 644 "$staging/daemon.plist" \(installedDaemonPath)
    tries=0
    until output=$(/bin/launchctl bootstrap system \(installedDaemonPath) 2>&1); do
        tries=$((tries + 1))
        [ "$tries" -lt 5 ] || fail "$output"
        /bin/sleep 1
    done
    """
}

@main
private struct CupkeeperApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var statusView: StatusItemView!
    private var sleepState: SleepState = .unknown
    private var isRunningCommand = false { didSet { if isRunningCommand { commandCount += 1 } } }
    private var commandCount = 0
    private var isQuitting = false
    /// Checked on disk, because a cancelled or failed command says nothing about whether the helper is there.
    private var helperInstalled: Bool {
        [installedHelperPath, installedDaemonPath].contains { FileManager.default.fileExists(atPath: $0) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusView = StatusItemView(frame: NSRect(x: 0, y: 0, width: 22, height: 20))
        statusView.onPrimaryClick = { [weak self] in self?.showMenu() }
        statusView.onSecondaryClick = { [weak self] in self?.toggleSleepPrevention() }
        statusItem.view = statusView
        refreshState()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isQuitting else { return .terminateCancel }
        isQuitting = true
        // A command that is still running starts the reset when it finishes.
        if !isRunningCommand { resetBeforeQuitting() }
        return .terminateLater
    }

    /// Turns sleep prevention off if it is really on, then lets the app quit.
    private func resetBeforeQuitting() {
        runCommand({
            if readSleepState() != .disabled { try self.changeSetting(enabled: false) }
            return .disabled
        }, completion: { error in
            self.isQuitting = self.sleepState == .disabled || self.confirmQuit(after: error)
            NSApp.reply(toApplicationShouldTerminate: self.isQuitting)
        })
    }

    private func confirmQuit(after error: Error?) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Cupkeeper couldn't turn sleep prevention off"
        alert.informativeText = [error?.localizedDescription, "If you quit now, this Mac won't sleep until you turn the setting off."]
            .compactMap { $0 }.joined(separator: "\n\n")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func showMenu() {
        let menu = NSMenu()
        let stateTitle: String
        switch sleepState {
        case .enabled: stateTitle = "Sleep prevention is on"
        case .disabled: stateTitle = "Sleep prevention is off"
        case .unknown: stateTitle = "Checking sleep setting…"
        }
        let stateItem = NSMenuItem(title: stateTitle, action: nil, keyEquivalent: "")
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Enable", action: #selector(enableSleepPrevention), keyEquivalent: "e"))
        menu.addItem(NSMenuItem(title: "Disable", action: #selector(disableSleepPrevention), keyEquivalent: "d"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: helperInstalled ? "Update Privileged Helper…" : "Install Privileged Helper…", action: #selector(installHelperFromMenu), keyEquivalent: ""))
        if helperInstalled {
            menu.addItem(NSMenuItem(title: "Uninstall Privileged Helper…", action: #selector(uninstallHelperFromMenu), keyEquivalent: ""))
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Exit Cupkeeper", action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items where item.action != nil { item.target = self }

        statusView.present(menu)
    }

    @objc private func enableSleepPrevention() {
        runSettingChange(enabled: true)
    }

    @objc private func disableSleepPrevention() {
        runSettingChange(enabled: false)
    }

    @objc private func installHelperFromMenu() {
        runCommand {
            try self.installHelper()
            return readSleepState()
        }
    }

    @objc private func uninstallHelperFromMenu() {
        runCommand {
            try self.uninstallHelper()
            return .disabled
        }
    }

    private func toggleSleepPrevention() {
        switch sleepState {
        case .enabled: disableSleepPrevention()
        case .disabled: enableSleepPrevention()
        case .unknown:
            // Don't guess: read the setting again, and let the user pick from the menu if that fails too.
            refreshState {
                if self.sleepState == .unknown { self.showMenu() } else { self.toggleSleepPrevention() }
            }
        }
    }

    private func runSettingChange(enabled: Bool) {
        runCommand {
            try self.changeSetting(enabled: enabled)
            return enabled ? .enabled : .disabled
        }
    }

    /// Runs blocking helper work off the main thread. `work` returns the setting it left behind;
    /// if it fails, the real setting is read again. Failures are shown unless `completion` takes them.
    private func runCommand(_ work: @escaping () throws -> SleepState, completion: ((Error?) -> Void)? = nil) {
        guard !isRunningCommand else { return }
        isRunningCommand = true
        statusView.isBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            var state = SleepState.unknown
            var failure: Error?
            do { state = try work() } catch { failure = error; state = readSleepState() }
            onMain { [state, failure] in
                self.isRunningCommand = false
                self.statusView.isBusy = false
                self.sleepState = state
                self.updateStatusItem()
                if let completion { return completion(failure) }
                // Checked before the alert, because a quit requested while it is open starts its own reset.
                let quitIsWaiting = self.isQuitting
                if let failure { self.showHelperFailure(failure) }
                if quitIsWaiting { self.resetBeforeQuitting() }
            }
        }
    }

    private func changeSetting(enabled: Bool) throws {
        let request = enabled ? HelperRequest.enable : .disable
        // Generous, because the helper only answers once pmset has finished.
        var reply = sendToHelper(request, timeout: 30)
        if reply == .unreachable {
            try installHelper()
            reply = sendToHelper(request, timeout: 30)
        }
        switch reply {
        case .done: return
        case .failed: throw HelperError("macOS rejected the change to the sleep setting.")
        case .unreachable: throw HelperError("The helper did not respond to the power-setting request.")
        case .timedOut:
            // The change may have gone through without an answer, so trust the setting itself.
            guard readSleepState() == (enabled ? .enabled : .disabled) else {
                throw HelperError("The helper took too long to answer. Try again, or choose Update Privileged Helper… from the menu.")
            }
        }
    }

    private func installHelper() throws {
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let helper = contents.appendingPathComponent("Library/LaunchServices/CupkeeperHelper").path
        let launchDaemon = contents.appendingPathComponent("Library/LaunchDaemons/app.cupkeeper.helper.plist").path
        guard FileManager.default.isExecutableFile(atPath: helper), FileManager.default.fileExists(atPath: launchDaemon) else {
            throw HelperError("Cupkeeper can't find its bundled helper. If you moved the app, quit it and open it again from its new location.")
        }
        guard let checksums = bundledChecksums() else {
            throw HelperError("This copy of Cupkeeper can't verify its bundled helper. Build it with build-app.sh.")
        }
        try runAsAdministrator(installScript(helper: helper, launchDaemon: launchDaemon, checksums: checksums, users: approvedUsers()))
        for _ in 0..<20 {
            if sendToHelper(.ping, timeout: 2) == .done { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw HelperError("macOS accepted the install command, but the helper did not answer after 5 seconds. Check the LaunchDaemon status.")
    }

    private func uninstallHelper() throws {
        let daemonPath = installedDaemonPath
        let helperPath = installedHelperPath
        try runAsAdministrator("/usr/bin/pmset -a disablesleep 0 && { /bin/launchctl bootout system \(daemonPath) >/dev/null 2>&1 || true; /bin/rm -f \(daemonPath) \(helperPath) \(helperSocketPath); }")
    }

    private func runAsAdministrator(_ command: String) throws {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        let output = Pipe()
        process.standardError = output
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let details = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw HelperError(details.isEmpty ? "macOS did not complete the administrator command." : details)
        }
    }

    private func showHelperFailure(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Cupkeeper couldn't reach its privileged helper"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }

    private func refreshState(completion: (() -> Void)? = nil) {
        let commandCount = commandCount
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let state = readSleepState()
            onMain {
                // A command that started after this read knows the setting better.
                guard let self, self.commandCount == commandCount else { return }
                self.sleepState = state
                self.updateStatusItem()
                completion?()
            }
        }
    }

    private func updateStatusItem() {
        statusView.state = sleepState
        switch sleepState {
        case .enabled: statusItem.button?.toolTip = "Cupkeeper: sleep prevention on"
        case .disabled: statusItem.button?.toolTip = "Cupkeeper: sleep prevention off"
        case .unknown: statusItem.button?.toolTip = "Cupkeeper: sleep state unavailable"
        }
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }
}

private final class StatusItemView: NSView {
    var state: SleepState = .unknown { didSet { needsDisplay = true } }
    var isBusy = false { didSet { needsDisplay = true } }
    var onPrimaryClick: (() -> Void)?
    var onSecondaryClick: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let isEnabled = state == .enabled
        let symbol = "cup.and.saucer.fill"
        let baseConfiguration = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        let configuration = isEnabled
            ? baseConfiguration.applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            : baseConfiguration
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Cupkeeper")?.withSymbolConfiguration(configuration) else { return }
        image.isTemplate = !isEnabled

        // Keep both states centered in the status item, with a slightly larger glyph.
        let imageRect = NSRect(x: -1, y: 1, width: 24, height: 20)
        image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : (state == .disabled ? 0.48 : 1))
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { onSecondaryClick?() }
        else { onPrimaryClick?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        onSecondaryClick?()
    }

    func present(_ menu: NSMenu) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

import AppKit
import Foundation
import Darwin

private let installedHelperPath = "/Library/PrivilegedHelperTools/app.cupkeeper.helper"
private let installedDaemonPath = "/Library/LaunchDaemons/app.cupkeeper.helper.plist"

private enum SleepState {
    case enabled
    case disabled
    case unknown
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
    /// Checked on disk, because a cancelled or failed command says nothing about whether the helper is there.
    private var helperInstalled: Bool {
        [installedHelperPath, installedDaemonPath].contains { FileManager.default.fileExists(atPath: $0) }
    }
    private var helperFailureDetails = ""

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusView = StatusItemView(frame: NSRect(x: 0, y: 0, width: 22, height: 20))
        statusView.onPrimaryClick = { [weak self] in self?.showMenu() }
        statusView.onSecondaryClick = { [weak self] in self?.toggleSleepPrevention() }
        statusItem.view = statusView
        refreshState()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard sleepState != .disabled else { return .terminateNow }
        guard !isRunningCommand else { return .terminateCancel }

        runSettingChange(enabled: false) { succeeded in
            if !succeeded {
                let alert = NSAlert()
                alert.messageText = "Cupkeeper couldn't turn sleep prevention off"
                alert.informativeText = "The app will stay open. Check that the privileged helper is installed, then try Exit again."
                alert.alertStyle = .warning
                alert.runModal()
            }
            sender.reply(toApplicationShouldTerminate: succeeded)
        }
        return .terminateLater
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
        guard !isRunningCommand else { return }
        isRunningCommand = true
        statusView.isBusy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let success = self?.installHelper() ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRunningCommand = false
                self.statusView.isBusy = false
                if !success {
                    self.showHelperFailure()
                }
            }
        }
    }

    @objc private func uninstallHelperFromMenu() {
        guard !isRunningCommand else { return }
        isRunningCommand = true
        statusView.isBusy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let success = self?.uninstallHelper() ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRunningCommand = false
                self.statusView.isBusy = false
                if success {
                    self.sleepState = .disabled
                    self.updateStatusItem()
                } else {
                    self.showHelperFailure()
                }
            }
        }
    }

    private func toggleSleepPrevention() {
        guard !isRunningCommand else { return }
        switch sleepState {
        case .enabled:
            disableSleepPrevention()
        case .disabled, .unknown:
            enableSleepPrevention()
        }
    }

    private func runSettingChange(enabled: Bool, completion: ((Bool) -> Void)? = nil) {
        guard !isRunningCommand else { return }
        isRunningCommand = true
        statusView.isBusy = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var success = self?.helperCommand(["--ping"]) ?? false
            if !success { success = self?.installHelper() ?? false }
            if success { success = self?.helperCommand([enabled ? "--enable" : "--disable"]) ?? false }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRunningCommand = false
                self.statusView.isBusy = false
                if success {
                    self.helperFailureDetails = ""
                    self.sleepState = enabled ? .enabled : .disabled
                } else {
                    self.sleepState = .unknown
                    if self.helperFailureDetails.isEmpty { self.helperFailureDetails = "The helper did not respond to the power-setting request." }
                    self.showHelperFailure()
                }
                self.updateStatusItem()
                completion?(success)
            }
        }
    }

    private func helperCommand(_ arguments: [String]) -> Bool {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchServices/CupkeeperHelper")
        let process = Process()
        process.executableURL = helper
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch { return false }
    }

    private func installHelper() -> Bool {
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let helper = contents.appendingPathComponent("Library/LaunchServices/CupkeeperHelper").path
        let launchDaemon = contents.appendingPathComponent("Library/LaunchDaemons/app.cupkeeper.helper.plist").path
        guard FileManager.default.isExecutableFile(atPath: helper), FileManager.default.fileExists(atPath: launchDaemon) else {
            helperFailureDetails = "This copy of Cupkeeper is missing its bundled helper. Open the latest build at \(Bundle.main.bundleURL.path)."
            return false
        }
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let daemonPath = installedDaemonPath
        let allowedUID = String(getuid())
        let command = "/bin/launchctl bootout system \(quote(daemonPath)) >/dev/null 2>&1 || true; /usr/bin/install -o root -g wheel -m 755 \(quote(helper)) \(quote(installedHelperPath)) && /usr/bin/install -o root -g wheel -m 644 \(quote(launchDaemon)) \(quote(daemonPath)) && /usr/bin/plutil -replace Sockets.CupkeeperSocket.SockPathOwner -integer \(allowedUID) \(quote(daemonPath)) && /bin/launchctl bootstrap system \(quote(daemonPath))"
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = errorPipe
        do {
            try process.run()
            process.waitUntilExit()
            let output = errorPipe.fileHandleForReading.readDataToEndOfFile()
            if process.terminationStatus != 0 {
                helperFailureDetails = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if helperFailureDetails.isEmpty { helperFailureDetails = "macOS did not complete helper installation." }
                return false
            }
            for _ in 0..<20 {
                if helperCommand(["--ping"]) { helperFailureDetails = ""; return true }
                Thread.sleep(forTimeInterval: 0.25)
            }
            helperFailureDetails = "macOS accepted the install command, but the helper did not answer after 5 seconds. Check the LaunchDaemon status."
            return false
        } catch {
            helperFailureDetails = error.localizedDescription
            return false
        }
    }

    private func uninstallHelper() -> Bool {
        let daemonPath = installedDaemonPath
        let helperPath = installedHelperPath
        let command = "/usr/bin/pmset -a disablesleep 0 && { /bin/launchctl bootout system \(daemonPath) >/dev/null 2>&1 || true; /bin/rm -f \(daemonPath) \(helperPath) /var/run/cupkeeper.sock; }"
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch { return false }
    }

    private func showHelperFailure() {
        let alert = NSAlert()
        alert.messageText = "Cupkeeper couldn't reach its privileged helper"
        alert.informativeText = helperFailureDetails.isEmpty
            ? "Install the helper from the menu and approve the macOS administrator prompt, then try again."
            : helperFailureDetails
        alert.alertStyle = .warning
        alert.runModal()
    }

    private func refreshState() {
        let commandCount = commandCount
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let state = readSleepState()
            DispatchQueue.main.async {
                // A command that started after this read knows the setting better.
                guard let self, self.commandCount == commandCount else { return }
                self.sleepState = state
                self.updateStatusItem()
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

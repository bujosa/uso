import AppKit
import SwiftUI

@MainActor
final class UpdateController {
    private(set) var isInstalling = false
    private var progress: NSPanel?

    func check() {
        NSApp.activate(ignoringOtherApps: true)
        if let progress {
            progress.makeKeyAndOrderFront(nil)
            return
        }
        showProgress("Checking for updates…")
        Task {
            defer {
                progress?.orderOut(nil)
                progress = nil
                isInstalling = false
            }
            do {
                let update = try await AppUpdate.check()
                progress?.orderOut(nil)
                guard let update else {
                    let alert = NSAlert()
                    alert.messageText = "You’re up to date"
                    alert.informativeText = "Uso \(AppVersion.current) is installed. No newer release is available."
                    alert.runModal()
                    return
                }

                let alert = NSAlert()
                alert.messageText = "Uso \(update.version) is available"
                alert.informativeText = "You have Uso \(AppVersion.current). Uso will download the update and restart."
                alert.addButton(withTitle: "Install and Restart")
                alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"
                guard alert.runModal() == .alertFirstButtonReturn else { return }

                isInstalling = true
                showProgress("Updating Uso to \(update.version)…")
                try await update.install { url in
                    try await Self.relaunch(url)
                }
                isInstalling = false
                AppExit.requested = true
                NSApp.terminate(nil)
            } catch {
                progress?.orderOut(nil)
                isInstalling = false
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Couldn’t update Uso"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "View Releases…")
                if alert.runModal() == .alertSecondButtonReturn {
                    NSWorkspace.shared.open(AppUpdate.releases)
                }
            }
        }
    }

    private func showProgress(_ message: String) {
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 80),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Uso Update"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.contentView = NSHostingView(
            rootView: HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(message)
            }.padding(24))
        window.center()
        window.makeKeyAndOrderFront(nil)
        progress = window
    }

    private static func relaunch(_ url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isTerminated else {
            throw UpdateError.launch
        }
    }
}

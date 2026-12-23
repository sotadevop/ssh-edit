import AppKit
import SwiftUI

@main struct SSHEditApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        // A single window, because two windows editing the same file would conflict.
        Window("SSHEdit", id: "main") {
            ContentView(windowGuard: appDelegate)
                .frame(minWidth: 600, minHeight: 360)
                .background(WindowReader { appDelegate.attach(to: $0) })
        }
        .defaultSize(width: 860, height: 540)
        .commands {
            AppCommands(appDelegate: appDelegate)
        }

        Settings {
            SettingsView()
        }
    }
}

/// Stands between the user and losing unsaved edits: macOS asks the app delegate before
/// quitting, and the window's close button and ⌘W are routed here too.
@Observable final class AppDelegate: NSObject, NSApplicationDelegate {
    var hasUnsavedChanges = false
    /// Set when a quit or close was held back; the window then asks Save / Don't Save / Cancel.
    var heldBack: HeldBack?
    @ObservationIgnored private weak var window: NSWindow?

    enum HeldBack: Equatable { case quit, close }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard hasUnsavedChanges else { return .terminateNow }
        heldBack = .quit
        return .terminateCancel
    }

    /// The app's only window; closing it ends the app, like other single-window Mac apps.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        // Remembers the window's size and place for the next start.
        window.setFrameAutosaveName("MainWindow")
        let close = window.standardWindowButton(.closeButton)
        close?.target = self
        close?.action = #selector(closeButtonClicked)
    }

    @objc private func closeButtonClicked() {
        requestClose()
    }

    /// ⌘W and the close button. Other windows, like Settings, close as usual.
    func requestClose() {
        guard let window, NSApp.keyWindow === window || NSApp.keyWindow == nil else {
            NSApp.keyWindow?.performClose(nil)
            return
        }
        if hasUnsavedChanges {
            heldBack = .close
        } else {
            window.close()
        }
    }

    /// Continues a held-back quit or close once the edits were saved or thrown away.
    func finish(_ action: HeldBack) {
        hasUnsavedChanges = false
        switch action {
        case .quit: NSApp.terminate(nil)
        case .close: window?.close()
        }
    }
}

/// Hands the SwiftUI window's NSWindow to the app delegate.
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { if let window = view.window { found(window) } }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { if let window = view.window { found(window) } }
    }
}

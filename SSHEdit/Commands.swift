import AppKit
import SwiftUI

/// What the window can do right now; nil means the command is greyed out in the menu bar.
struct WindowActions {
    var newHost: () -> Void
    var newKey: () -> Void
    var reload: () -> Void
    var find: () -> Void
    var openInTerminal: (() -> Void)?
    var duplicateHost: (() -> Void)?
    var deleteHost: (() -> Void)?
    var copyPublicKey: (() -> Void)?
    var changePassphrase: (() -> Void)?
    var trashKey: (() -> Void)?
}

/// Save and Discard Changes for the host or key page that is open; nil while nothing changed.
struct SaveAction {
    /// nil while a value is invalid.
    let save: (() -> Void)?
    let discard: () -> Void
}

extension FocusedValues {
    @Entry var windowActions: WindowActions?
    @Entry var saveAction: SaveAction?
}

/// The menu bar. Apple asks for every toolbar and context-menu command to be here too,
/// because people can hide the toolbar, and shortcuts here work even then.
struct AppCommands: Commands {
    let appDelegate: AppDelegate
    @FocusedValue(\.windowActions) private var actions
    @FocusedValue(\.saveAction) private var saveAction
    @AppStorage(SidebarSort.storageKey) private var sort = SidebarSort.name

    /// Always the newest release, so the link never needs updating.
    static let releasesPage = URL(string: "https://github.com/sotadevop/ssh-edit/releases/latest")!

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            // The browser goes online, not the app: SSHEdit itself never connects anywhere.
            Button("Check for Updates…") { NSWorkspace.shared.open(Self.releasesPage) }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Host…") { actions?.newHost() }
                .keyboardShortcut("n")
                .disabled(actions == nil)
            Button("New Key…") { actions?.newKey() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(actions == nil)
        }
        CommandGroup(replacing: .saveItem) {
            // Close is replaced too, so closing with unsaved edits asks first instead of losing them.
            Button("Close") { appDelegate.requestClose() }
                .keyboardShortcut("w")
            Button("Save") { saveAction?.save?() }
                .keyboardShortcut("s")
                .disabled(saveAction?.save == nil)
            Button("Discard Changes") { saveAction?.discard() }
                .disabled(saveAction == nil)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Duplicate…") { actions?.duplicateHost?() }
                .keyboardShortcut("d")
                .disabled(actions?.duplicateHost == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find") { actions?.find() }
                .keyboardShortcut("f")
                .disabled(actions == nil)
        }
        CommandGroup(after: .sidebar) {
            Picker("Sort By", selection: $sort) {
                ForEach(SidebarSort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Divider()
        }
        CommandMenu("Host") {
            Button("Open in Terminal") { actions?.openInTerminal?() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(actions?.openInTerminal == nil)
            Divider()
            Button("Delete Host…") { actions?.deleteHost?() }
                .keyboardShortcut(.delete)
                .disabled(actions?.deleteHost == nil)
            Divider()
            Button("Reload Config File") { actions?.reload() }
                .keyboardShortcut("r")
                .disabled(actions == nil)
        }
        CommandMenu("Key") {
            Button("Copy Public Key") { actions?.copyPublicKey?() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(actions?.copyPublicKey == nil)
            Divider()
            Button("Change Passphrase…") { actions?.changePassphrase?() }
                .disabled(actions?.changePassphrase == nil)
            Divider()
            Button("Move to Trash…") { actions?.trashKey?() }
                .disabled(actions?.trashKey == nil)
        }
    }
}

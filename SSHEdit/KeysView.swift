import AppKit
import SwiftUI

/// One key's details and which hosts use it. Read-only until Edit, like a host.
struct KeyDetail: View {
    let key: SSHKey
    let isProtected: Bool
    let usedBy: [HostEntry]
    /// True for a moment after copying; the button shows a checkmark meanwhile.
    var copied = false
    let copyPublicKey: () -> Void
    let nameProblem: (String) -> String?
    @Binding var hasUnsavedChanges: Bool
    @Binding var saveRequest: SaveRequest?
    /// Writes a new name and comment; the passphrase is only needed to change the comment.
    let apply: (_ name: String, _ comment: String, _ passphrase: String) async throws -> Void
    let changePassphrase: () -> Void
    let moveToTrash: () -> Void
    /// Called once the changes went through, before anything that was waiting on them.
    let saved: () -> Void
    /// Discard Changes and Save show instead of Edit once a field is clicked or something changed.
    @State private var isEditing = false
    @FocusState private var focusedField: KeyField?
    @State private var name: String
    @State private var comment: String
    @State private var asksPassphrase = false
    /// What the user asked for that waited on this save, like switching to another item.
    @State private var then: (() -> Void)?
    @State private var error: String?

    init(key: SSHKey, isProtected: Bool, usedBy: [HostEntry], copied: Bool = false,
         copyPublicKey: @escaping () -> Void, nameProblem: @escaping (String) -> String?,
         hasUnsavedChanges: Binding<Bool>, saveRequest: Binding<SaveRequest?>,
         apply: @escaping (String, String, String) async throws -> Void,
         changePassphrase: @escaping () -> Void, moveToTrash: @escaping () -> Void,
         saved: @escaping () -> Void) {
        self.key = key
        self.isProtected = isProtected
        self.usedBy = usedBy
        self.copied = copied
        self.copyPublicKey = copyPublicKey
        self.nameProblem = nameProblem
        _hasUnsavedChanges = hasUnsavedChanges
        _saveRequest = saveRequest
        self.apply = apply
        self.changePassphrase = changePassphrase
        self.moveToTrash = moveToTrash
        self.saved = saved
        _name = State(initialValue: key.name)
        _comment = State(initialValue: key.comment)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var hasChanges: Bool { trimmedName != key.name || comment != key.comment }
    private var problem: String? {
        (trimmedName == key.name ? nil : nameProblem(trimmedName)) ?? ConfigFileStore.problem(withComment: comment)
    }

    var body: some View {
        Form {
            Section("Key") {
                TextField("Name", text: $name, prompt: Text(key.name))
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .name)
                if trimmedName != key.name, !trimmedName.isEmpty, let problem = nameProblem(trimmedName) {
                    problemLabel(problem)
                }
                LabeledContent("Type", value: key.type)
                LabeledContent("Fingerprint") {
                    Text(key.fingerprint)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
                TextField("Comment", text: $comment, prompt: Text("None"))
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .comment)
                if let problem = ConfigFileStore.problem(withComment: comment) {
                    problemLabel(problem)
                }
                LabeledContent("Location", value: key.displayPath)
                LabeledContent("Passphrase") {
                    HStack {
                        if isProtected {
                            Text("Protected")
                        } else {
                            Label("None", systemImage: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                                .help("Anyone who gets a copy of this file can use the key")
                        }
                        // Its own small window, because the old passphrase has to be typed.
                        Button(isProtected ? "Change…" : "Add…", action: changePassphrase)
                    }
                }
            }
            Section {
                if usedBy.isEmpty {
                    Text("No host uses this key.").foregroundStyle(.secondary)
                } else {
                    ForEach(usedBy) { host in
                        Label(host.title, systemImage: host.isPattern ? "asterisk" : "server.rack")
                    }
                }
            } header: {
                Text("Used By")
            } footer: {
                Text(usedByFooter)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Move to Trash…", role: .destructive, action: moveToTrash)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(key.name)
        .onChange(of: hasChanges, initial: true) { _, changed in hasUnsavedChanges = changed }
        .onDisappear { hasUnsavedChanges = false }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(copied ? "Copied" : "Copy Public Key", systemImage: copied ? "checkmark" : "doc.on.doc",
                       action: copyPublicKey)
                    .contentTransition(.symbolEffect(.replace))
                    .help("Copy the public key, to paste into GitHub, Forgejo or a server")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            if isEditing || hasChanges {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Discard Changes", action: discardChanges)
                        .keyboardShortcut(.cancelAction)
                    Button("Save") { saveChanges() }
                        .buttonStyle(.glassProminent)
                        .disabled(!hasChanges || problem != nil)
                }
            } else {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") {
                        isEditing = true
                        focusedField = .name
                    }
                    .help("Rename the key or change its comment, or just click into a field")
                }
            }
        }
        .onChange(of: focusedField) { _, field in if field != nil { isEditing = true } }
        .focusedSceneValue(\.saveAction, hasChanges ? SaveAction(save: problem == nil ? { saveChanges() } : nil,
                                                                 discard: discardChanges) : nil)
        .onChange(of: saveRequest) { _, request in
            guard let request else { return }
            saveRequest = nil
            saveChanges(then: request.then)
        }
        .sheet(isPresented: $asksPassphrase, onDismiss: { then = nil }) {
            KeyPassphrasePrompt(keyName: key.name) { passphrase in
                save(passphrase: passphrase)
            }
        }
        .alert("Couldn't Save the Key", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private var usedByFooter: String {
        if trimmedName != key.name, !usedBy.isEmpty {
            return "These hosts are updated to the new name when you click Save."
        }
        return "The fingerprint is how GitHub, Forgejo and servers identify this key. Compare it there to check it's the same key."
    }

    private func discardChanges() {
        name = key.name
        comment = key.comment
        isEditing = false
        focusedField = nil
    }

    private func saveChanges(then: (() -> Void)? = nil) {
        guard hasChanges else {
            then?()
            return
        }
        self.then = then
        // ssh-keygen needs the passphrase to write a new comment into a protected key.
        if comment != key.comment && isProtected {
            asksPassphrase = true
        } else {
            save(passphrase: "")
        }
    }

    private func save(passphrase: String) {
        let waiting = then
        then = nil
        Task {
            do {
                try await apply(trimmedName, comment, passphrase)
                isEditing = false
                focusedField = nil
                saved()
                waiting?()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private enum KeyField { case name, comment }

/// Asks once for the passphrase that ssh-keygen needs to change a protected key's comment.
struct KeyPassphrasePrompt: View {
    let keyName: String
    let confirm: (String) -> Void
    @State private var passphrase = ""

    var body: some View {
        FormSheet(title: "Enter the Passphrase for \(keyName)", confirmLabel: "Save",
                  canConfirm: !passphrase.isEmpty) {
            confirm(passphrase)
        } content: {
            Section {
                SecureField("Passphrase", text: $passphrase)
            } footer: {
                Text("ssh-keygen needs it to write the new comment into the key file. SSHEdit doesn't keep it.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// What the user filled in for a new key.
struct NewKeyDraft: Equatable {
    var name = ""
    var type: KeyType = .ed25519
    var comment = ""
    var passphrase = ""
    var repeated = ""

    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    func problem(nameProblem: (String) -> String?) -> String? {
        nameProblem(trimmedName) ?? ConfigFileStore.problem(withComment: comment)
            ?? (passphrase == repeated ? nil : "The passphrases don't match.")
    }
}

/// Name, type, comment and passphrase for a new key; used on its own and in the New Host window.
struct NewKeySections: View {
    @Binding var draft: NewKeyDraft
    let nameProblem: (String) -> String?

    var body: some View {
        Section("New Key") {
            TextField("Name", text: $draft.name, prompt: Text("server_laptop"))
                .autocorrectionDisabled()
            if !draft.trimmedName.isEmpty, let problem = nameProblem(draft.trimmedName) {
                problemLabel(problem)
            }
            Picker("Type", selection: $draft.type) {
                ForEach(KeyType.available) { Text($0.title).tag($0) }
            }
            TextField("Comment", text: $draft.comment, prompt: Text("you@macbook"))
                .autocorrectionDisabled()
            if let problem = ConfigFileStore.problem(withComment: draft.comment) {
                problemLabel(problem)
            }
        }
        PassphraseSection(passphrase: $draft.passphrase, repeated: $draft.repeated)
    }
}

/// A new passphrase typed twice, with a plain warning when it's left empty.
struct PassphraseSection: View {
    @Binding var passphrase: String
    @Binding var repeated: String
    var title = "Passphrase"
    /// Shown after "Suggest" so the user can read and copy it; typed passphrases stay hidden.
    @State private var suggestion: String?
    @State private var revealsSuggestion = false
    @State private var copiedSuggestion = false

    var body: some View {
        Section {
            SecureField(title, text: $passphrase)
                .textContentType(.newPassword)
            SecureField("Repeat", text: $repeated)
                .textContentType(.newPassword)
            if !repeated.isEmpty, passphrase != repeated {
                problemLabel("The passphrases don't match.")
            }
            if let suggestion, suggestion == passphrase {
                LabeledContent("Suggested") {
                    HStack {
                        // Hidden until asked, like password fields elsewhere in macOS.
                        Text(revealsSuggestion ? suggestion : String(repeating: "\u{2022}", count: suggestion.count))
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        Button(revealsSuggestion ? "Hide" : "Show",
                               systemImage: revealsSuggestion ? "eye.slash" : "eye") { revealsSuggestion.toggle() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help(revealsSuggestion ? "Hide the passphrase" : "Show the passphrase")
                        // The icon turns into a checkmark in place, so the row never changes size.
                        Button(copiedSuggestion ? "Copied" : "Copy",
                               systemImage: copiedSuggestion ? "checkmark" : "doc.on.doc") {
                            Passphrase.copy(suggestion)
                            copiedSuggestion = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                copiedSuggestion = false
                            }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .contentTransition(.symbolEffect(.replace))
                        .help("Copy the passphrase so you can save it in the Passwords app")
                    }
                }
            } else {
                Button("Suggest Strong Passphrase") {
                    let new = Passphrase.generate()
                    passphrase = new
                    repeated = new
                    suggestion = new
                    revealsSuggestion = false
                }
            }
        } footer: {
            Text(footerText)
                .foregroundStyle(.secondary)
        }
    }

    private var footerText: String {
        if passphrase.isEmpty {
            return "Without a passphrase, anyone who gets a copy of the key file can use it."
        }
        if suggestion == passphrase {
            return "Save it in the Passwords app before you continue. SSHEdit never saves or logs your passphrase."
        }
        return "SSHEdit never saves or logs your passphrase. Turn on \u{201C}Remember Passphrase in Keychain\u{201D} for a host to type it only once."
    }
}

/// Strong passphrases in the style macOS suggests, such as "kexwob-7Hamzu-pyvqeg".
enum Passphrase {
    /// Three groups of six letters and digits with one capital: about 71 bits of randomness.
    /// SystemRandomNumberGenerator draws from the system's secure random source.
    static func generate() -> String {
        var random = SystemRandomNumberGenerator()
        let characters = Array("abcdefghijkmnopqrstuvwxyz23456789")
        var groups = (0..<3).map { _ in String((0..<6).map { _ in characters.randomElement(using: &random)! }) }
        let group = Int.random(in: 0..<3, using: &random)
        let position = Int.random(in: 0..<6, using: &random)
        var letters = Array(groups[group])
        // A fresh capital letter, because the character there may be a digit.
        letters[position] = "ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement(using: &random)!
        groups[group] = String(letters)
        return groups.joined(separator: "-")
    }

    /// Marked as concealed, the convention clipboard managers follow to not keep a copy.
    static func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }
}

func problemLabel(_ text: String) -> some View {
    Label(text, systemImage: "exclamationmark.circle.fill")
        .font(.callout)
        .foregroundStyle(.red)
}

struct NewKeySheet: View {
    let nameProblem: (String) -> String?
    let create: (NewKeyDraft) -> Void
    @State private var draft: NewKeyDraft

    init(name: String = "", comment: String, nameProblem: @escaping (String) -> String?,
         create: @escaping (NewKeyDraft) -> Void) {
        self.nameProblem = nameProblem
        self.create = create
        _draft = State(initialValue: NewKeyDraft(name: name, comment: comment))
    }

    var body: some View {
        FormSheet(title: "New Key", confirmLabel: "Create", canConfirm: draft.problem(nameProblem: nameProblem) == nil) {
            create(draft)
        } content: {
            NewKeySections(draft: $draft, nameProblem: nameProblem)
        }
    }
}

struct ChangePassphraseSheet: View {
    let key: SSHKey
    let isProtected: Bool
    let change: (_ old: String?, _ new: String) -> Void
    @State private var old = ""
    @State private var new = ""
    @State private var repeated = ""

    var body: some View {
        FormSheet(title: isProtected ? "Change Passphrase for \(key.name)" : "Add a Passphrase to \(key.name)",
                  confirmLabel: isProtected ? "Change Passphrase" : "Add Passphrase",
                  canConfirm: new == repeated && (isProtected || !new.isEmpty)) {
            change(isProtected ? old : nil, new)
        } content: {
            if isProtected {
                Section {
                    SecureField("Current Passphrase", text: $old)
                } footer: {
                    Text("Leave the new passphrase empty to remove it. If macOS remembers the old passphrase in your Keychain, ssh asks for the new one once.")
                        .foregroundStyle(.secondary)
                }
            }
            PassphraseSection(passphrase: $new, repeated: $repeated, title: "New Passphrase")
        }
    }
}


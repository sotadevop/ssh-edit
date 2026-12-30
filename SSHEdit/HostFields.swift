import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    /// False for a host from an included file, which is only shown. Sheets keep the default.
    @Entry var fieldsAreEditable = true
    /// Tells the host page that the user clicked into a field, so it shows Discard Changes and Save.
    @Entry var fieldFocused: () -> Void = {}
    /// Set by the Edit button to put the cursor in a field.
    @Entry var focusRequest: FocusRequest?
}

/// A new value each time, so pressing Edit twice still moves the cursor.
struct FocusRequest: Equatable {
    let field: HostField
    let id = UUID()
}

/// Address, user, port and key, shared by the host page and the New Host sheet.
struct ConnectionSections: View {
    @Binding var draft: HostDraft
    let keys: [KeyFile]
    /// Further IdentityFile lines ssh also tries; shown, not edited.
    var otherKeyFiles: [String] = []
    var inherited: [String: InheritedValue] = [:]
    /// Hidden while the New Host window creates a key, which fills in the key file itself.
    var showsIdentity = true
    /// Where "Other…" starts looking for a key file.
    var keyFolder = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh")
    /// Offers "Create New Key…" in the key menu when set.
    var createKey: (() -> Void)?
    /// For All Hosts: an address, port or key for every host would break most of them,
    /// so these rows only show when the file already sets them, to be able to clear them.
    var onlyWhenSet = false
    @State private var choosesFile = false
    @Environment(\.fieldsAreEditable) private var editable

    var body: some View {
        let rows: [(String, HostField, String)] = [
            ("Address", .hostName, "web.example.com"), ("User", .user, "Not Set"), ("Port", .port, "22"),
        ].filter { !onlyWhenSet || !draft[$0.1].isEmpty }
        if !rows.isEmpty {
            Section("Connection") {
                ForEach(rows, id: \.1) { label, field, prompt in
                    FieldRow(label: label, field: field, prompt: prompt, inherited: inherited, draft: $draft)
                }
            }
        }
        if showsIdentity && (!onlyWhenSet || !draft[.identityFile].isEmpty) {
            identitySection
        }
    }

    private var identitySection: some View {
        Section {
            if editable {
                keyPicker
            } else {
                LabeledContent("Key File", value: keyName(for: currentPath))
            }
            ProblemLabel(field: .identityFile, draft: draft)
            OverrideNote(field: .identityFile, inherited: inherited)
            ForEach(otherKeyFiles, id: \.self) { file in
                LabeledContent("Also Tried", value: file)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Identity")
        }
    }

    /// Read-only, a listed key shows by name; anything else by its path.
    private func keyName(for path: String) -> String {
        if path.isEmpty { return noneLabel }
        return keys.first { $0.path == path }?.name ?? path
    }

    private var keyPicker: some View {
        Picker("Key File", selection: keyChoice) {
            Text(noneLabel).tag("")
            if !keys.isEmpty {
                Divider()
                ForEach(keys, id: \.self) { key in
                    Text(key.name).tag(key.path)
                }
            }
            if isCustomPath {
                Divider()
                Text(currentPath).tag(currentPath)
            }
            Divider()
            if createKey != nil {
                Text("Create New Key…").tag(Self.createTag)
            }
            Text("Other…").tag(Self.otherTag)
        }
        // SwiftUI's own file dialog opens after the menu has closed, so nothing stalls.
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { useKeyFile(url) }
        }
        .fileDialogDefaultDirectory(keyFolder)
        .fileDialogBrowserOptions(.includeHiddenFiles)
    }

    private static let otherTag = "\u{0}other"
    private static let createTag = "\u{0}create"

    private var currentPath: String { draft[.identityFile] }

    /// A path in the config that isn't one of the listed keys still gets its own menu item.
    private var isCustomPath: Bool {
        !currentPath.isEmpty && !keys.contains { $0.path == currentPath }
    }

    private var noneLabel: String {
        inherited["identityfile"].map { "\($0.value) (from \($0.source))" } ?? "None"
    }

    private var keyChoice: Binding<String> {
        Binding {
            currentPath
        } set: { choice in
            if choice == Self.otherTag {
                choosesFile = true
            } else if choice == Self.createTag {
                createKey?()
            } else {
                draft[editing: .identityFile] = choice
            }
        }
    }

    /// Only the chosen path is used; the file isn't opened.
    private func useKeyFile(_ url: URL) {
        var path = url.path(percentEncoded: false)
        // IdentityFile names the private half; picking the .pub file means the same key.
        if path.hasSuffix(".pub") { path.removeLast(4) }
        draft[editing: .identityFile] = (path as NSString).abbreviatingWithTildeInPath
    }
}

/// Common ssh settings as switches and fields, each with a plain explanation.
/// Switching one off removes its line, so ssh falls back to its default.
struct OptionsSection: View {
    @Binding var draft: HostDraft
    var inherited: [String: InheritedValue] = [:]
    /// For All Hosts: only the options that are safe and useful for every host, in one list.
    /// The others still show when the file already sets them, so they can be switched off.
    var forAllHosts = false
    /// Starts closed on every host page and after every start, so the page stays short (sota's choice).
    @State private var showsMore = false
    @Environment(\.fieldsAreEditable) private var editable

    /// Settings tucked under "More Options". The passphrase and "only this key" switches stay
    /// visible, because a host with its own key usually wants both.
    private static let moreFields: [HostField] = [
        .compression, .forwardAgent, .serverAliveInterval, .connectTimeout, .proxyJump,
    ]

    /// Forwarding keys or one jump host for every server is a risk, and "only this key"
    /// breaks hosts that have no key of their own.
    private static let allHostsFields: Set<HostField> = [.useKeychain, .compression, .serverAliveInterval, .connectTimeout]

    var body: some View {
        if forAllHosts {
            Section {
                keychainToggle
                optionRows { Self.allHostsFields.contains($0) || !draft[$0].isEmpty }
            } header: {
                Text("Options")
            } footer: {
                footer
            }
        } else {
            standardSections
        }
    }

    private var keychainToggle: some View {
        Toggle(isOn: keychainBinding) {
            Text("Remember Passphrase in Keychain")
            Text("Type your key's passphrase once. macOS keeps it in your Keychain, and the key stays unlocked until you log out or restart."
                 + inheritedNote(.useKeychain))
        }
        .disabled(!editable)
    }

    private var onlyThisKeyToggle: some View {
        toggle(.identitiesOnly, "Only Use This Key",
               "Stops ssh from trying every key, which avoids \"too many authentication failures\".")
    }

    @ViewBuilder private func optionRows(_ shows: (HostField) -> Bool) -> some View {
        if shows(.identitiesOnly) {
            onlyThisKeyToggle
        }
        if shows(.compression) {
            toggle(.compression, "Compression", "Can speed things up on slow connections.")
        }
        if shows(.forwardAgent) {
            toggle(.forwardAgent, "Forward My Keys",
                   "Lets the server use your keys to log in elsewhere. Only for servers you fully trust.")
        }
        if shows(.serverAliveInterval) {
            FieldRow(label: "Keep Alive Every", field: .serverAliveInterval, prompt: "Off",
                     unit: "seconds", inherited: inherited, draft: $draft)
        }
        if shows(.connectTimeout) {
            FieldRow(label: "Give Up After", field: .connectTimeout, prompt: "System Default",
                     unit: "seconds", inherited: inherited, draft: $draft)
        }
        if shows(.proxyJump) {
            FieldRow(label: "Connect Through", field: .proxyJump, prompt: "jump.example.com",
                     inherited: inherited, draft: $draft)
        }
    }

    @ViewBuilder private var standardSections: some View {
        Section {
            keychainToggle
            onlyThisKeyToggle
            moreOptionsRow
        } header: {
            Text("Options")
        } footer: {
            if !moreBinding.wrappedValue { footer }
        }

        // A section of its own, so every option gets a full row with the usual spacing and dividers.
        if moreBinding.wrappedValue {
            Section {
                optionRows { Self.moreFields.contains($0) }
            } footer: {
                footer
            }
        }
    }

    private var footer: some View {
        Text("Clear a field or switch an option off to remove that line from the file.")
            .foregroundStyle(.secondary)
    }

    /// A full-width row like "Show More" in System Settings; clicking anywhere on it opens the options.
    private var moreOptionsRow: some View {
        Button {
            withAnimation { moreBinding.wrappedValue.toggle() }
        } label: {
            HStack {
                Text("More Options")
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(moreBinding.wrappedValue ? 90 : 0))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // A home-made row, so it has to tell VoiceOver itself whether it's open.
        .accessibilityLabel("More Options")
        .accessibilityValue(moreBinding.wrappedValue ? "Expanded" : "Collapsed")
        .accessibilityHint("Shows less common settings")
    }

    /// Opens by itself when a hidden field can't be saved, so the reason is never out of sight.
    private var moreBinding: Binding<Bool> {
        Binding {
            showsMore || Self.moreFields.contains { $0.problem(with: draft[$0]) != nil }
        } set: {
            showsMore = $0
        }
    }

    /// One switch covers two settings: storing the passphrase and loading the key.
    private var keychainBinding: Binding<Bool> {
        Binding {
            draft.isOn(.useKeychain, inherited: value(.useKeychain))
        } set: { on in
            draft.set(.useKeychain, on: on, inherited: value(.useKeychain))
            draft.set(.addKeysToAgent, on: on, inherited: value(.addKeysToAgent))
        }
    }

    private func toggle(_ field: HostField, _ title: String, _ explanation: String) -> some View {
        Toggle(isOn: Binding {
            draft.isOn(field, inherited: value(field))
        } set: {
            draft.set(field, on: $0, inherited: value(field))
        }) {
            Text(title)
            Text(explanation + inheritedNote(field))
        }
        .disabled(!editable)
    }

    private func value(_ field: HostField) -> String? {
        inherited[field.keyword.lowercased()]?.value
    }

    /// Tells the user why a switch is on or off without a line of its own.
    private func inheritedNote(_ field: HostField) -> String {
        guard let source = inherited[field.keyword.lowercased()] else { return "" }
        if source.overridesOwn {
            return " ssh uses \"\(source.value)\" from \(source.source), which comes earlier in the file."
        }
        guard draft[field].isEmpty else { return "" }
        return " Set to \"\(source.value)\" by \(source.source)."
    }
}

/// A labeled text field with its problem shown underneath in red.
struct FieldRow: View {
    let label: String
    let field: HostField
    let prompt: String
    var unit: String?
    var inherited: [String: InheritedValue] = [:]
    @Binding var draft: HostDraft
    @Environment(\.fieldsAreEditable) private var editable
    @Environment(\.fieldFocused) private var fieldFocused
    @Environment(\.focusRequest) private var focusRequest
    @FocusState private var isFocused: Bool

    var body: some View {
        if editable {
            HStack {
                TextField(label, text: $draft[editing: field], prompt: Text(inheritedPrompt(field, inherited) ?? prompt))
                    .autocorrectionDisabled()
                    .focused($isFocused)
                    .onChange(of: isFocused) { _, focused in if focused { fieldFocused() } }
                    .onChange(of: focusRequest) { _, request in if request?.field == field { isFocused = true } }
                if let unit {
                    Text(unit).foregroundStyle(.secondary)
                }
            }
        } else {
            // Plain text for included files; still selectable to copy.
            LabeledContent(label) {
                if draft[field].isEmpty {
                    // An example address is a hint for typing, not a value, so it reads "Not Set" here.
                    Text(inheritedPrompt(field, inherited) ?? (prompt.contains("example.com") ? "Not Set" : prompt))
                        .foregroundStyle(.tertiary)
                } else {
                    Text(unit.map { "\(draft[field]) \($0)" } ?? draft[field])
                        .textSelection(.enabled)
                }
            }
        }
        ProblemLabel(field: field, draft: draft)
        OverrideNote(field: field, inherited: inherited)
    }
}

/// The grey hint in an empty field, for example "60 (from Host *)".
func inheritedPrompt(_ field: HostField, _ inherited: [String: InheritedValue]) -> String? {
    inherited[field.keyword.lowercased()].map { "\($0.value) (from \($0.source))" }
}

/// Explains when an earlier block wins over the host's own value, which surprises most people.
struct OverrideNote: View {
    let field: HostField
    let inherited: [String: InheritedValue]

    var body: some View {
        if let source = inherited[field.keyword.lowercased()], source.overridesOwn {
            // Only the symbol is coloured, so the text stays readable on light backgrounds.
            Label {
                Text("ssh uses \"\(source.value)\" from \(source.source), because it comes earlier in the file.")
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "info.circle.fill").foregroundStyle(.orange)
            }
            .font(.callout)
        }
    }
}

struct ProblemLabel: View {
    let field: HostField
    let draft: HostDraft

    var body: some View {
        if let problem = field.problem(with: draft[field]) {
            Label(problem, systemImage: "exclamationmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.red)
        }
    }
}

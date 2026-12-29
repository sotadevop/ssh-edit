import SwiftUI

/// What the sidebar can show: a host, or a key.
enum SidebarItem: Hashable {
    case host(HostEntry.ID)
    case key(SSHKey.ID)
    case match(MatchBlock.ID)
    /// A host from a file pulled in by Include, shown read-only.
    case included(file: IncludedFile.ID, host: HostEntry.ID)
    /// "All Hosts" before the file has a "Host *" block; saving creates it.
    case newAllHosts
}

extension HostEntry {
    /// "Host *": settings for every host.
    var isAllHosts: Bool { patterns == ["*"] }

    /// What the app calls the host; "Host *" reads as "All Hosts".
    var displayName: String { isAllHosts ? "All Hosts" : title }

    /// Stands in for "Host *" until the file has one.
    static let newAllHosts = HostEntry(id: -1, patterns: ["*"], identityFiles: [], lineRange: 0..<0)
}

/// Asks the host page to save, then run `then` once the save went through.
struct SaveRequest: Equatable {
    let id = UUID()
    let then: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// Something the user asked for while a host had unsaved edits; it runs after Save or Don't Save.
struct PendingAction: Identifiable {
    let id = UUID()
    let run: () -> Void
}

/// What the name sheet is asking for.
enum NameRequest: Identifiable {
    case add
    case duplicate(HostEntry)

    var id: String {
        switch self {
        case .add: "add"
        case .duplicate(let host): "duplicate-\(host.id)"
        }
    }
}

/// How the sidebar orders hosts and keys; chosen in View > Sort By.
enum SidebarSort: String, CaseIterable {
    case name
    case recent

    static let storageKey = "sidebarSort"

    var title: String {
        switch self {
        case .name: "Name"
        case .recent: "Most Recent"
        }
    }
}

/// When each host was last added, saved or connected to in SSHEdit, for "Most Recent".
/// Kept in the app's preferences by host name; nothing about the hosts themselves.
enum RecentHosts {
    private static let key = "recentHosts"

    static func touch(_ title: String) {
        var dates = all
        dates[title] = Date.now.timeIntervalSince1970
        UserDefaults.standard.set(dates, forKey: key)
    }

    static var all: [String: Double] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    static func rename(_ oldTitle: String, to newTitle: String) {
        var dates = all
        guard let date = dates.removeValue(forKey: oldTitle) else { return }
        dates[newTitle] = date
        UserDefaults.standard.set(dates, forKey: key)
    }
}

struct ContentView: View {
    let windowGuard: AppDelegate
    @State private var model = ConfigModel()
    @State private var selection: SidebarItem?
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var nameRequest: NameRequest?
    @State private var hostToDelete: HostEntry?
    @State private var keyToTrash: SSHKey?
    @State private var keyForPassphrase: SSHKey?
    @State private var showsNewKey = false
    @State private var notice: Notice?
    @State private var detailHasChanges = false
    @State private var pendingAction: PendingAction?
    @State private var saveRequest: SaveRequest?
    /// Bumped by Don't Save, so the host page starts over from what's in the file.
    @State private var detailGeneration = 0
    @State private var copiedKey: String?
    /// The last selection, by host title or key name, so the app opens where it was left.
    @AppStorage("lastSelection") private var lastSelection = ""
    @AppStorage(HostKindChoices.storageKey) private var kinds = HostKindChoices()
    @State private var restoredSelection = false

    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    var body: some View {
        content
            // Not the app's name: Apple titles windows by what they show. Pages override this.
            .navigationTitle("Hosts")
            .navigationSubtitle(model.store.displayPath)
            .onAppear {
                model.reload()
                restoreSelection()
            }
            // Coming back to the app picks up changes made elsewhere, like in a text editor,
            // so there's no need for a Reload button. It never throws away unsaved edits.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if !detailHasChanges { model.reloadIfChanged() }
            }
            .onChange(of: selection) { _, item in rememberSelection(item) }
            .alert(item: $notice) { notice in
                Alert(title: Text(notice.title), message: Text(notice.message))
            }
            .onChange(of: detailHasChanges, initial: true) { _, changed in windowGuard.hasUnsavedChanges = changed }
            .onChange(of: windowGuard.heldBack) { _, held in
                guard let held else { return }
                windowGuard.heldBack = nil
                guarded { windowGuard.finish(held) }
            }
            // Apple's standard question, the same for switching, quitting, closing and other commands.
            .confirmationDialog(
                "Do you want to save the changes you made to \u{201C}\(selectedHost?.displayName ?? selectedKey?.name ?? (selection == .newAllHosts ? "All Hosts" : "this item"))\u{201D}?",
                isPresented: Binding(get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }),
                presenting: pendingAction
            ) { pending in
                Button("Save") { saveRequest = SaveRequest(then: pending.run) }
                Button("Don't Save", role: .destructive) {
                    discardEdits()
                    pending.run()
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Your changes will be lost if you don't save them.")
            }
            .focusedSceneValue(\.windowActions, windowActions)
            .overlay(alignment: .bottom) {
                if let working = model.working {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(working)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 20)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
        case .missing:
            ContentUnavailableView(
                "No SSH Config",
                systemImage: "doc.badge.plus",
                description: Text("There is no file at \(model.store.displayPath) yet.")
            )
        case .failed(let message):
            ContentUnavailableView(
                "Can't Open the SSH Config",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        case .loaded(let config):
            NavigationSplitView {
                HostList(
                    config: config,
                    included: model.includedFiles,
                    keys: model.sshKeys,
                    search: search,
                    selection: guardedSelection,
                    onDuplicate: requestDuplicate,
                    onDelete: requestDelete,
                    onOpenInTerminal: openInTerminal,
                    onTrashKey: { keyToTrash = $0 }
                )
                .searchable(text: $search, placement: .sidebar, prompt: "Search")
                .searchFocused($searchFocused)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
                .toolbar {
                    Menu("Add", systemImage: "plus") {
                        Button("New Host…") { guarded { nameRequest = .add } }
                        Button("New Key…") { guarded { showsNewKey = true } }
                    }
                    .help("Add a host or create a key")
                }
            } detail: {
                detail(in: config)
            }
            .sheet(item: $nameRequest) { request in
                nameSheet(for: request, in: config)
            }
            .sheet(isPresented: $showsNewKey) {
                NewKeySheet(comment: KeyNaming.suggestedComment(host: "", user: ""),
                            nameProblem: model.store.problem(withKeyName:)) { draft in
                    performInBackground("Couldn't Create the Key") {
                        selection = .key(try await model.createKey(draft).name)
                    }
                }
            }
            .sheet(item: $keyForPassphrase) { key in
                ChangePassphraseSheet(key: key, isProtected: model.protectedKeys.contains(key.name)) { old, new in
                    performInBackground("Couldn't Change the Passphrase") {
                        try await model.changePassphrase(of: key, from: old, to: new)
                    }
                }
            }
            .confirmationDialog(
                "Move \u{201C}\(keyToTrash?.name ?? "")\u{201D} to the Trash?",
                isPresented: Binding(get: { keyToTrash != nil }, set: { if !$0 { keyToTrash = nil } }),
                presenting: keyToTrash
            ) { key in
                Button("Move to Trash", role: .destructive) { trash(key) }
                Button("Cancel", role: .cancel) {}
            } message: { key in
                Text(trashMessage(for: key))
            }
            .confirmationDialog(
                "Delete \u{201C}\(hostToDelete?.title ?? "")\u{201D}?",
                isPresented: Binding(get: { hostToDelete != nil }, set: { if !$0 { hostToDelete = nil } }),
                presenting: hostToDelete
            ) { host in
                Button("Delete", role: .destructive) { delete(host) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its settings are removed from the config file. A backup is made first.")
            }
        }
    }

    @ViewBuilder private func detail(in config: SSHConfig) -> some View {
        switch selection {
        case .host(let id):
            if let host = config.hosts.first(where: { $0.id == id }) {
                HostDetail(host: host, warnings: config.warnings(for: host), keys: model.keys,
                           keyFolder: model.store.url.deletingLastPathComponent(),
                           inherited: config.inheritedValues(for: host),
                           hasUnsavedChanges: $detailHasChanges,
                           saveRequest: $saveRequest,
                           save: { draft in
                               try model.save(draft, for: host)
                               let title = draft.names.joined(separator: " ")
                               if title != host.title { renamed(host.title, to: title) }
                               RecentHosts.touch(title)
                           },
                           createKey: { try await model.createKey($0) },
                           keyNameProblem: model.store.problem(withKeyName:),
                           openInTerminal: TerminalLauncher.canOpen(host) ? { openInTerminal(host) } : nil,
                           serverIdentity: serverIdentityActions(for: host),
                           renaming: host.isPattern ? nil : HostRenaming(
                               problem: { config.problem(withNames: $0, forHost: host.id) },
                               jumpingThrough: { config.hostsJumping(through: $0, except: host.id).map(\.title) }),
                           saved: { detailHasChanges = false })
                .id("\(host.id)#\(detailGeneration)")
            } else {
                noHostSelected
            }
        case .key(let name):
            if let key = model.sshKeys.first(where: { $0.name == name }) {
                KeyDetail(key: key, isProtected: model.protectedKeys.contains(key.name),
                          usedBy: model.hosts(using: key),
                          copied: copiedKey == key.name,
                          copyPublicKey: { copyPublicKey(key) },
                          nameProblem: model.store.problem(withKeyName:),
                          hasUnsavedChanges: $detailHasChanges,
                          saveRequest: $saveRequest,
                          apply: { name, comment, passphrase in try await changeKey(key, name: name, comment: comment,
                                                                               passphrase: passphrase) },
                          changePassphrase: { keyForPassphrase = key },
                          moveToTrash: { keyToTrash = key },
                          saved: { detailHasChanges = false })
                .id("\(key.name)#\(detailGeneration)")
            } else {
                noHostSelected
            }
        case .newAllHosts:
            HostDetail(host: .newAllHosts, keys: model.keys,
                       keyFolder: model.store.url.deletingLastPathComponent(),
                       hasUnsavedChanges: $detailHasChanges,
                       saveRequest: $saveRequest,
                       save: { draft in selection = .host(try model.saveAllHosts(draft)) },
                       createKey: { try await model.createKey($0) },
                       keyNameProblem: model.store.problem(withKeyName:),
                       saved: { detailHasChanges = false })
            .id("all-hosts#\(detailGeneration)")
        case .match(let id):
            if let block = config.matchBlocks.first(where: { $0.id == id }) {
                MatchDetail(block: block)
            } else {
                noHostSelected
            }
        case .included(let fileID, let hostID):
            if let file = model.includedFiles.first(where: { $0.id == fileID }),
               let host = file.config.hosts.first(where: { $0.id == hostID }) {
                HostDetail(host: host, warnings: file.config.warnings(for: host), keys: model.keys,
                           readOnlyFile: file.displayPath, save: { _ in },
                           openInTerminal: TerminalLauncher.canOpen(host) ? { openInTerminal(host) } : nil)
                .id("\(fileID)#\(hostID)")
            } else {
                noHostSelected
            }
        case nil:
            noHostSelected
        }
    }

    @ViewBuilder private func nameSheet(for request: NameRequest, in config: SSHConfig) -> some View {
        switch request {
        case .add:
            HostNameSheet(title: "New Host", confirmLabel: "Add", initialName: "", asksForDetails: true,
                          keys: model.keys, keyFolder: model.store.url.deletingLastPathComponent(),
                          problem: config.problem(withNewName:),
                          keyNameProblem: model.store.problem(withKeyName:)) { name, draft, newKey in
                performInBackground("Couldn't Add the Host") {
                    if let newKey {
                        selection = .host(try await model.addHost(named: name, with: draft, newKey: newKey))
                    } else {
                        selection = .host(try model.addHost(named: name, with: draft))
                    }
                    RecentHosts.touch(name)
                }
            }
        case .duplicate(let host):
            HostNameSheet(title: "Duplicate \(host.title)", confirmLabel: "Duplicate",
                          initialName: (host.patterns.first ?? "host") + "-copy", asksForDetails: false,
                          problem: config.problem(withNewName:)) { name, _, _ in
                perform("Couldn't Duplicate the Host") {
                    let result = try model.duplicateHost(host, as: name)
                    selection = .host(result.id)
                    RecentHosts.touch(name)
                    if !result.skipped.isEmpty {
                        notice = Notice(
                            title: "Some Settings Were Left Out",
                            message: "SSHEdit never copies settings that run commands: \(result.skipped.joined(separator: ", ")). Add them by hand if you need them."
                        )
                    }
                }
            }
        }
    }

    private var noHostSelected: some View {
        ContentUnavailableView("No Host Selected", systemImage: "server.rack",
                               description: Text("Choose a host or a key on the left."))
    }

    // MARK: - Unsaved edits

    /// Runs `action` now, or after the user answers Save / Don't Save / Cancel if a host has unsaved edits.
    private func guarded(_ action: @escaping () -> Void) {
        if detailHasChanges {
            pendingAction = PendingAction(run: action)
        } else {
            action()
        }
    }

    private func discardEdits() {
        detailHasChanges = false
        detailGeneration += 1
    }

    /// Only for a single server with a plain name, which is passed to ssh as the host to look up.
    private func serverIdentityActions(for host: HostEntry) -> ServerIdentityActions? {
        guard TerminalLauncher.canOpen(host), let alias = TerminalLauncher.alias(for: host) else { return nil }
        return ServerIdentityActions(lookUp: { try await model.serverIdentity(of: alias) },
                                     forget: { try await model.forget($0) })
    }

    /// Switching goes through the same question. Hosts are remembered by name,
    /// because saving first can shift line numbers.
    private var guardedSelection: Binding<SidebarItem?> {
        Binding {
            selection
        } set: { newValue in
            guard newValue != selection else { return }
            if case .host(let id) = newValue, let title = model.config?.hosts.first(where: { $0.id == id })?.title {
                guarded { selectHost(titled: title) }
            } else {
                guarded { selection = newValue }
            }
        }
    }

    private var selectedHost: HostEntry? {
        guard case .host(let id) = selection else { return nil }
        return model.config?.hosts.first { $0.id == id }
    }

    private var selectedKey: SSHKey? {
        guard case .key(let name) = selection else { return nil }
        return model.sshKeys.first { $0.name == name }
    }

    private func host(titled title: String) -> HostEntry? {
        model.config?.hosts.first { $0.title == title }
    }

    private func selectHost(titled title: String) {
        selection = host(titled: title).map { .host($0.id) }
    }

    // MARK: - Remembering

    private func rememberSelection(_ item: SidebarItem?) {
        guard restoredSelection else { return }
        switch item {
        case .host:
            // Only remembered, not counted as "recent": the list shouldn't jump when clicked.
            if let title = selectedHost?.title { lastSelection = "host:" + title }
        case .key(let name):
            lastSelection = "key:" + name
        case .match, .included, .newAllHosts, nil:
            lastSelection = ""
        }
    }

    private func restoreSelection() {
        defer { restoredSelection = true }
        if lastSelection.hasPrefix("host:") {
            selectHost(titled: String(lastSelection.dropFirst(5)))
        } else if lastSelection.hasPrefix("key:") {
            let name = String(lastSelection.dropFirst(4))
            if model.sshKeys.contains(where: { $0.name == name }) { selection = .key(name) }
        }
    }

    // MARK: - Menu bar

    private var windowActions: WindowActions {
        let host = selectedHost
        let key = selectedKey
        return WindowActions(
            newHost: { guarded { nameRequest = .add } },
            newKey: { guarded { showsNewKey = true } },
            reload: { if !detailHasChanges { model.reload() } else { guarded { model.reload() } } },
            find: { searchFocused = true },
            openInTerminal: host.flatMap { host in TerminalLauncher.canOpen(host) ? { openInTerminal(host) } : nil },
            duplicateHost: host.map { host in { requestDuplicate(host) } },
            deleteHost: host.map { host in { requestDelete(host) } },
            copyPublicKey: key.map { key in { copyPublicKey(key) } },
            changePassphrase: key.map { key in { keyForPassphrase = key } },
            trashKey: key.map { key in { keyToTrash = key } }
        )
    }

    // MARK: - Actions

    private func requestDuplicate(_ host: HostEntry) {
        let title = host.title
        guarded { if let host = self.host(titled: title) { nameRequest = .duplicate(host) } }
    }

    private func requestDelete(_ host: HostEntry) {
        let title = host.title
        guarded { if let host = self.host(titled: title) { hostToDelete = host } }
    }

    /// What SSHEdit remembers by host name moves along: group, recent use and last selection.
    private func renamed(_ oldTitle: String, to newTitle: String) {
        kinds.rename(oldTitle, to: newTitle)
        RecentHosts.rename(oldTitle, to: newTitle)
        lastSelection = "host:" + newTitle
    }

    private func delete(_ host: HostEntry) {
        perform("Couldn't Delete the Host") {
            try model.deleteHost(host)
            selection = nil
        }
    }

    private func openInTerminal(_ host: HostEntry) {
        RecentHosts.touch(host.title)
        if !TerminalLauncher.open(host) {
            notice = Notice(title: "Couldn't Open Terminal",
                            message: "macOS didn't find an app for ssh links. Type ssh \(host.patterns.first ?? "") in Terminal instead.")
        }
    }

    /// The Copy button turns into a checkmark for a moment; that's the whole confirmation.
    private func copyPublicKey(_ key: SSHKey) {
        perform("Couldn't Copy the Public Key") {
            let text = try model.store.publicKeyText(of: key)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copiedKey = key.name
            Task {
                try? await Task.sleep(for: .seconds(2))
                if copiedKey == key.name { copiedKey = nil }
            }
        }
    }

    /// The comment is changed first, under the old name, then the key is renamed.
    private func changeKey(_ key: SSHKey, name: String, comment: String, passphrase: String) async throws {
        if comment != key.comment {
            try await model.setComment(comment, of: key, passphrase: passphrase)
        }
        if name != key.name {
            do {
                try model.renameKey(key, to: name)
            } catch where comment != key.comment {
                throw EditError.invalidValue("The comment was changed, but the key wasn't renamed. \(error.localizedDescription)")
            }
            selection = .key(name)
        }
    }

    private func trashMessage(for key: SSHKey) -> String {
        let users = model.hosts(using: key).map(\.title)
        var message = "Both \(key.name) and \(key.name).pub go to the Trash, so you can put them back from there."
        if !users.isEmpty {
            message += " \(users.joined(separator: ", ")) still use this key and can't log in with it until you pick another key or put it back."
        }
        return message
    }

    private func trash(_ key: SSHKey) {
        perform("Couldn't Move the Key to the Trash") {
            try model.trashKey(key)
            if selection == .key(key.name) { selection = nil }
        }
    }

    private func perform(_ title: String, _ action: () throws -> Void) {
        do {
            try action()
        } catch {
            notice = Notice(title: title, message: error.localizedDescription)
        }
    }

    /// For work that waits on ssh-keygen: the window stays usable meanwhile.
    private func performInBackground(_ title: String, _ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
            } catch {
                notice = Notice(title: title, message: error.localizedDescription)
            }
        }
    }
}

struct HostList: View {
    let config: SSHConfig
    let included: [IncludedFile]
    let keys: [SSHKey]
    let search: String
    @Binding var selection: SidebarItem?
    let onDuplicate: (HostEntry) -> Void
    let onDelete: (HostEntry) -> Void
    let onOpenInTerminal: (HostEntry) -> Void
    let onTrashKey: (SSHKey) -> Void
    @AppStorage(SidebarSort.storageKey) private var sort = SidebarSort.name
    // Folded sections stay folded the next time the app opens.
    @AppStorage("showsSharedRules") private var showsSharedRules = true
    @AppStorage("showsServices") private var showsServices = true
    @AppStorage("showsDevices") private var showsDevices = true
    @AppStorage(HostKindChoices.storageKey) private var kinds = HostKindChoices()
    @AppStorage("showsKeys") private var showsKeys = true
    @AppStorage("showsMatchRules") private var showsMatchRules = true
    @AppStorage("showsIncluded") private var showsIncluded = true

    var body: some View {
        let hosts = sorted(config.hosts.filter(matches))
        let servers = hosts.filter { !$0.isPattern }
        let services = servers.filter { kinds.kind(of: $0) == .service }
        let devices = servers.filter { kinds.kind(of: $0) == .device }
        let patterns = hosts.filter(\.isPattern)
        let shownKeys = sorted(keys.filter(matches))
        let matchRules = config.matchBlocks.filter { search.isEmpty || $0.conditions.localizedCaseInsensitiveContains(search) }
        let includedHosts = included.flatMap { file in sorted(file.config.hosts.filter(matches)).map { (file, $0) } }

        List(selection: $selection) {
            // Shared rules first: they apply to the hosts below them.
            let offersAllHosts = !config.hosts.contains(where: \.isAllHosts)
                && (search.isEmpty || "All Hosts".localizedCaseInsensitiveContains(search))
            if !patterns.isEmpty || offersAllHosts {
                Section("Shared Rules", isExpanded: $showsSharedRules) {
                    if offersAllHosts {
                        Label("All Hosts", systemImage: "asterisk")
                            .tag(SidebarItem.newAllHosts)
                    }
                    ForEach(patterns) { host in
                        row(host, systemImage: "asterisk")
                    }
                }
            }
            if !services.isEmpty {
                Section("Services", isExpanded: $showsServices) {
                    ForEach(services) { host in
                        row(host, systemImage: "cloud")
                    }
                }
            }
            if !devices.isEmpty {
                Section("Devices", isExpanded: $showsDevices) {
                    ForEach(devices) { host in
                        row(host, systemImage: "server.rack")
                    }
                }
            }
            if !matchRules.isEmpty {
                Section("Match Rules", isExpanded: $showsMatchRules) {
                    ForEach(matchRules) { block in
                        Label(block.conditions, systemImage: "arrow.triangle.branch")
                            .lineLimit(1)
                            .tag(SidebarItem.match(block.id))
                    }
                }
            }
            if !includedHosts.isEmpty {
                Section("From Included Files", isExpanded: $showsIncluded) {
                    ForEach(includedHosts, id: \.1.id) { file, host in
                        includedRow(host, in: file)
                    }
                }
            }
            if !shownKeys.isEmpty {
                Section("Keys", isExpanded: $showsKeys) {
                    ForEach(shownKeys) { key in
                        Label(key.name, systemImage: "key")
                            .tag(SidebarItem.key(key.name))
                            .contextMenu {
                                Button("Move to Trash…", systemImage: "trash", role: .destructive) { onTrashKey(key) }
                            }
                    }
                }
            }
        }
        .onDeleteCommand {
            switch selection {
            case .host(let id):
                if let host = config.hosts.first(where: { $0.id == id }) { onDelete(host) }
            case .key(let name):
                if let key = keys.first(where: { $0.name == name }) { onTrashKey(key) }
            case .match, .included, .newAllHosts, nil:
                break
            }
        }
        .overlay {
            if !search.isEmpty && hosts.isEmpty && shownKeys.isEmpty && matchRules.isEmpty && includedHosts.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if config.hosts.isEmpty && keys.isEmpty {
                ContentUnavailableView("No Hosts", systemImage: "server.rack",
                                       description: Text("Click + to add one."))
            }
        }
    }

    /// Read-only, so only Open in Terminal; the file's name shows under the host.
    private func includedRow(_ host: HostEntry, in file: IncludedFile) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(host.displayName)
                Text(file.url.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: host.isPattern ? "asterisk" : "server.rack")
        }
        .tag(SidebarItem.included(file: file.id, host: host.id))
        .contextMenu {
            if TerminalLauncher.canOpen(host) {
                Button("Open in Terminal", systemImage: "terminal") { onOpenInTerminal(host) }
            }
        }
    }

    private func row(_ host: HostEntry, systemImage: String) -> some View {
        Label {
            HStack {
                Text(host.displayName)
                if !config.warnings(for: host).isEmpty {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .help("This host has settings that weaken security")
                        .accessibilityLabel("Security warning")
                }
            }
        } icon: {
            Image(systemName: systemImage)
        }
            .tag(SidebarItem.host(host.id))
            .contextMenu {
                if TerminalLauncher.canOpen(host) {
                    Button("Open in Terminal", systemImage: "terminal") { onOpenInTerminal(host) }
                    Divider()
                }
                Button("Duplicate…", systemImage: "plus.square.on.square") { onDuplicate(host) }
                if !host.isPattern {
                    if kinds.kind(of: host) == .service {
                        Button("Move to Devices", systemImage: "server.rack") { kinds.move(host, to: .device) }
                    } else {
                        Button("Move to Services", systemImage: "cloud") { kinds.move(host, to: .service) }
                    }
                }
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { onDelete(host) }
            }
    }

    private func sorted(_ hosts: [HostEntry]) -> [HostEntry] {
        let byName = hosts.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard sort == .recent else { return byName }
        let recent = RecentHosts.all
        // Stable, so hosts never used in SSHEdit keep their A to Z order at the end.
        return byName.enumerated().sorted { a, b in
            let (da, db) = (recent[a.element.title] ?? 0, recent[b.element.title] ?? 0)
            return da != db ? da > db : a.offset < b.offset
        }.map(\.element)
    }

    private func sorted(_ keys: [SSHKey]) -> [SSHKey] {
        let byName = keys.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard sort == .recent else { return byName }
        return byName.enumerated().sorted { a, b in
            let (da, db) = (a.element.created ?? .distantPast, b.element.created ?? .distantPast)
            return da != db ? da > db : a.offset < b.offset
        }.map(\.element)
    }

    /// Search looks at the name, address and user of hosts, and the name and comment of keys.
    private func matches(_ host: HostEntry) -> Bool {
        search.isEmpty || [host.title, host.hostName ?? "", host.user ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(search) }
    }

    private func matches(_ key: SSHKey) -> Bool {
        search.isEmpty || key.name.localizedCaseInsensitiveContains(search)
            || key.comment.localizedCaseInsensitiveContains(search)
    }
}

/// Opens a Terminal window running "ssh <name>", so the config's settings apply.
/// The app itself never connects; Terminal and ssh do, when the user asks.
enum TerminalLauncher {
    /// Only plain names are passed on, so a strange Host name can't sneak an option
    /// like "-oProxyCommand=…" onto ssh's command line.
    static func alias(for host: HostEntry) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return host.patterns.first { pattern in
            !pattern.isEmpty && !pattern.hasPrefix("-") && pattern.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
        }
    }

    static func canOpen(_ host: HostEntry) -> Bool {
        !host.isPattern && alias(for: host) != nil
    }

    @discardableResult
    static func open(_ host: HostEntry) -> Bool {
        guard canOpen(host), let alias = alias(for: host) else { return false }
        var link = URLComponents()
        link.scheme = "ssh"
        link.host = alias
        guard let url = link.url else { return false }
        return NSWorkspace.shared.open(url)
    }
}

/// Asks for a host name, and for a new host all its connection details, checking them while typing.
struct HostNameSheet: View {
    let title: String
    let confirmLabel: String
    let asksForDetails: Bool
    let keys: [KeyFile]
    let keyFolder: URL
    let problem: (String) -> String?
    let keyNameProblem: (String) -> String?
    let confirm: (String, HostDraft, NewKeyDraft?) -> Void
    @State private var name: String
    @State private var draft = HostDraft()
    @State private var createsKey = false
    @State private var newKey: NewKeyDraft
    /// The last name and comment suggested from Settings; once the user types their own, they're left alone.
    @State private var suggestedKeyName = ""
    @State private var suggestedComment = ""

    init(title: String, confirmLabel: String, initialName: String, asksForDetails: Bool,
         keys: [KeyFile] = [], keyFolder: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh"),
         problem: @escaping (String) -> String?,
         keyNameProblem: @escaping (String) -> String? = { _ in nil },
         confirm: @escaping (String, HostDraft, NewKeyDraft?) -> Void) {
        self.title = title
        self.confirmLabel = confirmLabel
        self.asksForDetails = asksForDetails
        self.keys = keys
        self.keyFolder = keyFolder
        self.problem = problem
        self.keyNameProblem = keyNameProblem
        self.confirm = confirm
        _name = State(initialValue: initialName)
        _newKey = State(initialValue: NewKeyDraft())
    }

    private var keyProblem: String? {
        createsKey ? newKey.problem(nameProblem: keyNameProblem) : nil
    }

    private func suggestKeyName() {
        if newKey.name == suggestedKeyName {
            suggestedKeyName = KeyNaming.suggestedName(host: trimmedName, user: draft[.user])
            newKey.name = suggestedKeyName
        }
        if newKey.comment == suggestedComment {
            suggestedComment = KeyNaming.suggestedComment(host: trimmedName, user: draft[.user])
            newKey.comment = suggestedComment
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var nameProblem: String? { problem(trimmedName) }

    var body: some View {
        FormSheet(title: title, confirmLabel: confirmLabel,
                  canConfirm: nameProblem == nil && draft.isValid && keyProblem == nil) {
            confirm(trimmedName, draft, createsKey ? newKey : nil)
        } content: {
            Section {
                TextField("Name", text: $name, prompt: Text("web-server"))
                    .autocorrectionDisabled()
                if !trimmedName.isEmpty, let nameProblem {
                    problemLabel(nameProblem)
                }
            } footer: {
                Text("The name is what you type after ssh, as in ssh \(trimmedName.isEmpty ? "web-server" : trimmedName).")
                    .foregroundStyle(.secondary)
            }
            if asksForDetails {
                ConnectionSections(draft: $draft, keys: keys, showsIdentity: !createsKey, keyFolder: keyFolder)
                Section {
                    Toggle(isOn: $createsKey) {
                        Text("Create a New Key for This Host")
                        Text("SSHEdit makes the key with ssh-keygen and sets this host to use only that key.")
                    }
                }
                if createsKey {
                    NewKeySections(draft: $newKey, nameProblem: keyNameProblem)
                }
            }
        }
        .onChange(of: [trimmedName, draft[.user], String(createsKey)], initial: true) { suggestKeyName() }
    }
}

/// Checks a host's new name against the rest of the config. Only single hosts of the main
/// config get one: renaming a rule with * would change which hosts it covers.
struct HostRenaming {
    let problem: ([String]) -> String?
    /// Titles of other hosts whose ProxyJump uses one of these names.
    let jumpingThrough: ([String]) -> [String]
}

struct HostDetail: View {
    let host: HostEntry
    let warnings: [ConfigWarning]
    let keys: [KeyFile]
    let keyFolder: URL
    let inherited: [String: InheritedValue]
    /// Set for a host from an included file: shown, never changed.
    let readOnlyFile: String?
    @Binding var hasUnsavedChanges: Bool
    @Binding var saveRequest: SaveRequest?
    let save: (HostDraft) throws -> Void
    /// Makes a key for this host; nil where keys can't be made.
    let createKey: ((NewKeyDraft) async throws -> SSHKey)?
    let keyNameProblem: (String) -> String?
    let openInTerminal: (() -> Void)?
    /// Set for a single server of the main config; nil for shared rules and previews.
    let serverIdentity: ServerIdentityActions?
    /// Shows the Name field; nil where the name can't be changed.
    let renaming: HostRenaming?
    /// Called once a save went through, before anything that was waiting on it.
    let saved: () -> Void
    @State private var draft: HostDraft
    /// Discard Changes and Save show instead of Edit once a field is clicked or something changed.
    @State private var isEditing = false
    @State private var focusRequest: FocusRequest?
    @State private var showsNewKey = false
    @State private var error: (title: String, message: String)?
    @FocusState private var nameFocused: Bool

    init(host: HostEntry, warnings: [ConfigWarning] = [], keys: [KeyFile] = [],
         keyFolder: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh"),
         inherited: [String: InheritedValue] = [:],
         readOnlyFile: String? = nil,
         hasUnsavedChanges: Binding<Bool> = .constant(false),
         saveRequest: Binding<SaveRequest?> = .constant(nil),
         save: @escaping (HostDraft) throws -> Void,
         createKey: ((NewKeyDraft) async throws -> SSHKey)? = nil,
         keyNameProblem: @escaping (String) -> String? = { _ in nil },
         openInTerminal: (() -> Void)? = nil,
         serverIdentity: ServerIdentityActions? = nil,
         renaming: HostRenaming? = nil,
         saved: @escaping () -> Void = {}) {
        self.host = host
        self.warnings = warnings
        self.keys = keys
        self.keyFolder = keyFolder
        self.inherited = inherited
        self.readOnlyFile = readOnlyFile
        _hasUnsavedChanges = hasUnsavedChanges
        _saveRequest = saveRequest
        self.save = save
        self.createKey = createKey
        self.keyNameProblem = keyNameProblem
        self.openInTerminal = openInTerminal
        self.serverIdentity = serverIdentity
        self.renaming = renaming
        self.saved = saved
        _draft = State(initialValue: HostDraft(host))
    }

    private var hasChanges: Bool { readOnlyFile == nil && draft.hasChanges(comparedTo: host) }
    private var canSave: Bool { draft.isValid && nameProblem == nil }

    private var nameProblem: String? {
        draft.names == HostDraft(host).names ? nil : renaming?.problem(draft.names)
    }

    /// Names the host had that the new name leaves out; anything using them stops working.
    private var removedNames: [String] {
        host.patterns.filter { old in !draft.names.contains { $0.lowercased() == old.lowercased() } }
    }

    var body: some View {
        Form {
            if host.isAllHosts {
                Section {
                    Label("These settings apply to every host that doesn't set them itself. SSHEdit keeps them at the end of the file, because ssh uses the first value it finds.",
                          systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
            if let readOnlyFile {
                Section {
                    Label("This host comes from \(readOnlyFile), which an Include line pulls in. SSHEdit shows included files but doesn't change them yet.",
                          systemImage: "doc.text")
                        .foregroundStyle(.secondary)
                }
            }
            if renaming != nil {
                nameSection
            }
            if !warnings.isEmpty {
                Section("Security Warnings") {
                    ForEach(warnings, id: \.self) { warning in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(warning.setting).font(.headline)
                                Text(warning.reason).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                        }
                    }
                }
            }
            ConnectionSections(draft: $draft, keys: keys, otherKeyFiles: Array(host.identityFiles.dropFirst()),
                               inherited: inherited, keyFolder: keyFolder,
                               createKey: createKey == nil ? nil : { showsNewKey = true },
                               onlyWhenSet: host.isAllHosts)
            if let serverIdentity {
                ServerIdentitySection(actions: serverIdentity)
                    // Looks up again after a save, which may have changed the address or port.
                    // Without an address, the name is what ssh connects to, so a new name counts too.
                    .id([host.title] + ["hostname", "port", "hostkeyalias", "userknownhostsfile"].map { host.value(for: $0) ?? "" })
            }
            OptionsSection(draft: $draft, inherited: inherited, forAllHosts: host.isAllHosts)
        }
        .environment(\.fieldsAreEditable, readOnlyFile == nil)
        .environment(\.fieldFocused, { isEditing = true })
        .environment(\.focusRequest, focusRequest)
        .onChange(of: hasChanges) { _, changed in if changed { isEditing = true } }
        .formStyle(.grouped)
        .navigationTitle(host.displayName)
        .onChange(of: hasChanges, initial: true) { _, changed in hasUnsavedChanges = changed }
        .onDisappear { hasUnsavedChanges = false }
        .toolbar {
            if let openInTerminal {
                ToolbarItem(placement: .primaryAction) {
                    Button("Open in Terminal", systemImage: "terminal", action: openInTerminal)
                        .help(hasChanges ? "Connect with the saved settings; your unsaved changes aren't used"
                                         : "Open a Terminal window and connect with ssh")
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            if readOnlyFile == nil {
                if isEditing || hasChanges {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Discard Changes", action: discardChanges)
                            .keyboardShortcut(.cancelAction)
                        Button("Save") { saveChanges() }
                            .buttonStyle(.glassProminent)
                            .disabled(!hasChanges || !canSave)
                    }
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit") {
                            isEditing = true
                            focusRequest = FocusRequest(field: .hostName)
                        }
                        .help("Change this host's settings, or just click into a field")
                    }
                }
            }
        }
        .focusedSceneValue(\.saveAction, hasChanges ? SaveAction(save: canSave ? { saveChanges() } : nil,
                                                                 discard: discardChanges) : nil)
        .onChange(of: saveRequest) { _, request in
            guard let request else { return }
            saveRequest = nil
            saveChanges(then: request.then)
        }
        .sheet(isPresented: $showsNewKey) {
            NewKeySheet(name: KeyNaming.suggestedName(host: host.patterns.first ?? "", user: draft[.user]),
                        comment: KeyNaming.suggestedComment(host: host.patterns.first ?? "", user: draft[.user]),
                        nameProblem: keyNameProblem) { newKey in
                useNewKey(newKey)
            }
        }
        .alert(error?.title ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error?.message ?? "")
        }
    }

    private var nameSection: some View {
        Section {
            TextField("Name", text: $draft.name, prompt: Text(host.title))
                .autocorrectionDisabled()
                .focused($nameFocused)
                .onChange(of: nameFocused) { _, focused in if focused { isEditing = true } }
            if let nameProblem {
                Label(nameProblem, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Host")
        } footer: {
            Text(nameFooter)
                .foregroundStyle(.secondary)
        }
    }

    /// Explains the name, or once it changes, what else still uses the old one.
    private var nameFooter: String {
        let removed = removedNames
        guard !removed.isEmpty, nameProblem == nil else {
            return "The name you type after ssh, as in \u{201C}ssh \(draft.names.first ?? host.patterns.first ?? "")\u{201D}."
        }
        let old = removed.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
        var notes: [String] = []
        let jumping = renaming?.jumpingThrough(removed) ?? []
        if !jumping.isEmpty {
            notes.append("\(jumping.joined(separator: ", ")) \(jumping.count == 1 ? "connects" : "connect") through \(old) with ProxyJump. Change that too, or it stops working.")
        }
        if draft[.hostName].isEmpty && inherited["hostname"] == nil {
            notes.append("This host has no address, so ssh connects to the name itself. To keep reaching the same server, type \(old) into Address.")
        }
        notes.append("Scripts, git remotes and Terminal commands that use \(old) need the new name too.")
        return notes.joined(separator: " ")
    }

    private func discardChanges() {
        draft = HostDraft(host)
        isEditing = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    /// Saves straight away; the backup and the ssh check still happen behind the scenes.
    private func saveChanges(then: (() -> Void)? = nil) {
        guard hasChanges else {
            then?()
            return
        }
        do {
            try save(draft)
            isEditing = false
            NSApp.keyWindow?.makeFirstResponder(nil)
            saved()
            then?()
        } catch {
            self.error = ("Couldn't Save", error.localizedDescription)
        }
    }

    /// The key is made right away; the host only uses it once the user saves.
    private func useNewKey(_ newKey: NewKeyDraft) {
        guard let createKey else { return }
        Task {
            do {
                let key = try await createKey(newKey)
                draft[editing: .identityFile] = key.displayPath
                draft[editing: .identitiesOnly] = "yes"
                if !newKey.passphrase.isEmpty {
                    draft[editing: .useKeychain] = "yes"
                    draft[editing: .addKeysToAgent] = "yes"
                }
            } catch {
                self.error = ("Couldn't Create the Key", error.localizedDescription)
            }
        }
    }
}

// Previews use made-up data so they never open the real config.
#Preview {
    HostDetail(host: HostEntry(
        id: 0, patterns: ["web"], hostName: "web.example.com", user: "deploy", port: "2222",
        identityFiles: ["~/.ssh/id_example"], lineRange: 0..<5,
        values: ["hostname": "web.example.com", "user": "deploy", "port": "2222", "compression": "yes"]
    ), save: { _ in })
}

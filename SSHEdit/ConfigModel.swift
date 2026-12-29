import SwiftUI

/// Holds what the window shows: the loaded config, or why there is none.
@Observable final class ConfigModel {
    enum State {
        case loading
        case loaded(SSHConfig)
        case missing
        case failed(String)
    }

    let store: ConfigFileStore
    private(set) var state: State = .loading
    private(set) var keys: [KeyFile] = []
    private(set) var sshKeys: [SSHKey] = []
    /// Names of keys that need a passphrase, checked by ssh-keygen in the background when the list loads.
    private(set) var protectedKeys: Set<String> = []
    /// Files pulled in by Include lines, shown read-only.
    private(set) var includedFiles: [IncludedFile] = []
    /// What ssh-keygen is doing right now, for the progress note; nil when idle.
    private(set) var working: String?
    @ObservationIgnored private var protectionCheck: Task<Void, Never>?

    init(store: ConfigFileStore = .standard) {
        self.store = store
    }

    var config: SSHConfig? {
        if case .loaded(let config) = state { config } else { nil }
    }

    /// What the SSH folder looked like at the last reload.
    @ObservationIgnored private var lastStamp: [String] = []

    /// Reads everything again, but only if a file in the SSH folder changed since last time,
    /// so coming back to the app is instant when nothing happened.
    func reloadIfChanged() {
        if store.folderStamp() != lastStamp { reload() }
    }

    func reload() {
        lastStamp = store.folderStamp()
        keys = store.keyFiles()
        sshKeys = store.keys()
        checkProtection()
        do {
            state = try store.load().map(State.loaded) ?? .missing
        } catch {
            state = .failed(error.localizedDescription)
        }
        includedFiles = config.map(store.includedFiles(of:)) ?? []
    }

    /// One ssh-keygen run per key, so it happens in the background; the window doesn't wait for it.
    private func checkProtection() {
        let store = store
        let keys = sshKeys
        protectionCheck?.cancel()
        protectionCheck = Task {
            let names = await Task.detached(priority: .userInitiated) {
                Set(keys.filter(store.isPassphraseProtected).map(\.name))
            }.value
            if !Task.isCancelled { protectedKeys = names }
        }
    }

    /// ssh-keygen can take a few seconds (RSA and post-quantum keys especially), so it runs
    /// off the main thread and the window stays responsive meanwhile.
    private func inBackground<Result: Sendable>(_ title: String,
                                                _ work: @escaping @Sendable () throws -> Result) async throws -> Result {
        working = title
        defer {
            working = nil
            reload()
        }
        return try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    /// Works out the edit: only fields that differ from the file change.
    func prepareSave(_ draft: HostDraft, for host: HostEntry) throws -> PendingSave {
        guard case .loaded(let original) = state else { throw EditError.hostNotFound }
        let saved = HostDraft(host)
        var edited = original
        for field in HostField.allCases where draft[field] != saved[field] {
            try edited.set(field, to: draft[field], inHost: host.id)
        }
        // The Host line keeps its place, so the host's id stays the same after a rename.
        if draft.names != saved.names {
            try edited.renameHost(host.id, to: draft.names)
        }
        return PendingSave(original: original, edited: edited)
    }

    /// Writes the edit through the store's safe save.
    func confirm(_ pending: PendingSave) throws {
        try store.save(pending.edited, replacing: pending.original)
        reload()
    }

    func save(_ draft: HostDraft, for host: HostEntry) throws {
        try confirm(prepareSave(draft, for: host))
    }

    /// Adds the host and writes every field the user filled in, in one save. With `newKey`,
    /// the key is created first and the host set up to use only that key.
    /// Creates the key first, then adds the host set up to use only that key.
    func addHost(named name: String, with draft: HostDraft, newKey: NewKeyDraft) async throws -> HostEntry.ID {
        var draft = draft
        let key = try await createKey(newKey)
        draft[.identityFile] = key.displayPath
        draft[.identitiesOnly] = "yes"
        if !newKey.passphrase.isEmpty {
            draft[.useKeychain] = "yes"
            draft[.addKeysToAgent] = "yes"
        }
        do {
            return try addHost(named: name, with: draft)
        } catch {
            throw EditError.invalidValue("The key \(key.name) was created, but the host wasn't added. \(error.localizedDescription)")
        }
    }

    /// Adds the host and writes every field the user filled in, in one save.
    func addHost(named name: String, with draft: HostDraft) throws -> HostEntry.ID {
        try apply { config in
            let id = try config.addHost(named: name, hostName: draft[.hostName])
            for field in HostField.allCases where field != .hostName && !draft[field].isEmpty {
                try config.set(field, to: draft[field], inHost: id)
            }
            return id
        }
    }

    /// Saves settings for all hosts, creating the "Host *" block at the end of the file if needed.
    func saveAllHosts(_ draft: HostDraft) throws -> HostEntry.ID {
        try apply { config in
            let id = config.allHostsBlock()
            for field in HostField.allCases where !draft[field].isEmpty {
                try config.set(field, to: draft[field], inHost: id)
            }
            return id
        }
    }

    func deleteHost(_ host: HostEntry) throws {
        try apply { try $0.deleteHost(host.id) }
    }

    func duplicateHost(_ host: HostEntry, as name: String) throws -> (id: HostEntry.ID, skipped: [String]) {
        try apply { try $0.duplicateHost(host.id, as: name) }
    }

    func hosts(using key: SSHKey) -> [HostEntry] {
        config?.hosts(usingKeyAt: key.privateURL.path(percentEncoded: false), home: store.homePath) ?? []
    }

    /// The config with every IdentityFile for the key pointed at the new name, not yet saved.
    func previewKeyRename(_ key: SSHKey, to name: String) -> PendingSave? {
        guard let original = config else { return nil }
        var edited = original
        edited.renameIdentityFiles(from: key.privateURL.path(percentEncoded: false), toName: name, home: store.homePath)
        return PendingSave(original: original, edited: edited)
    }

    func renameKey(_ key: SSHKey, to name: String) throws {
        let pending = previewKeyRename(key, to: name)
        try store.renameKey(key, to: name, config: pending?.edited, original: pending?.original)
        reload()
    }

    func createKey(_ draft: NewKeyDraft) async throws -> SSHKey {
        let store = store
        let (name, type, comment, passphrase) = (draft.trimmedName, draft.type, draft.comment, draft.passphrase)
        return try await inBackground("Creating \(name)…") {
            try store.createKey(named: name, type: type, comment: comment, passphrase: passphrase)
        }
    }

    func setComment(_ comment: String, of key: SSHKey, passphrase: String) async throws {
        let store = store
        try await inBackground("Changing the comment…") {
            try store.setComment(comment, of: key, passphrase: passphrase)
        }
    }

    func changePassphrase(of key: SSHKey, from old: String?, to new: String) async throws {
        let store = store
        try await inBackground("Changing the passphrase…") {
            try store.changePassphrase(of: key, from: old, to: new)
        }
    }

    /// Off the main thread, because ssh and ssh-keygen run here; the config isn't reloaded,
    /// so unsaved edits on the host page stay.
    func serverIdentity(of alias: String) async throws -> ServerIdentity {
        let store = store
        return try await Task.detached(priority: .userInitiated) { try store.serverIdentity(of: alias) }.value
    }

    func forget(_ identity: ServerIdentity) async throws {
        let store = store
        try await Task.detached(priority: .userInitiated) { try store.forget(identity) }.value
    }

    func trashKey(_ key: SSHKey) throws {
        defer { reload() }
        try store.trashKey(key)
    }

    /// Every change goes the same way: edit a copy, save it safely, read the file back.
    private func apply<Result>(_ change: (inout SSHConfig) throws -> Result) throws -> Result {
        guard case .loaded(let original) = state else { throw EditError.hostNotFound }
        var edited = original
        let result = try change(&edited)
        try store.save(edited, replacing: original)
        reload()
        return result
    }
}


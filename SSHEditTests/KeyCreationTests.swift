import Foundation
import Testing
@testable import SSHEdit

// Throwaway keys in a temp folder with made-up passphrases; never the real ~/.ssh.

@MainActor
struct KeyCreationTests {
    private let folder: URL
    private let configURL: URL
    private let store: ConfigFileStore

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditKeyCreationTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        configURL = folder.appending(path: "fake_config")
        store = ConfigFileStore(url: configURL)
    }

    @Test func createsProtectedAndUnprotectedKeys() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let locked = try store.createKey(named: "id_locked", type: .ed25519, comment: "test@example.com", passphrase: "correct horse")
        let open = try store.createKey(named: "id_open", type: .rsa, comment: "", passphrase: "")
        // Only Macs whose ssh-keygen knows post-quantum keys (macOS 27.2 and later) offer them.
        if KeyType.available.contains(.postQuantum) {
            let quantum = try store.createKey(named: "id_pq", type: .postQuantum, comment: "", passphrase: "")
            #expect(quantum.type == "ML-DSA-44 + Ed25519 (post-quantum)")
        }

        #expect(locked.type == "ED25519" && locked.comment == "test@example.com")
        #expect(open.type == "RSA")
        #expect(store.isPassphraseProtected(locked))
        #expect(!store.isPassphraseProtected(open))
        let mode = try FileManager.default.attributesOfItem(atPath: locked.privateURL.path(percentEncoded: false))[.posixPermissions] as? Int
        #expect(mode == 0o600, "ssh-keygen keeps the private file owner-only")
        #expect(throws: ConfigFileStore.KeyError.self) {
            try store.createKey(named: "id_locked", type: .ed25519, comment: "", passphrase: "")
        }
    }

    @Test func changesTheCommentOnlyWithTheRightPassphrase() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try store.createKey(named: "id_test", type: .ed25519, comment: "old@example.com", passphrase: "secret phrase")

        #expect(throws: ConfigFileStore.KeyError.self) {
            try store.setComment("new@example.com", of: key, passphrase: "wrong")
        }
        try store.setComment("new@example.com", of: key, passphrase: "secret phrase")
        let updated = try #require(store.keys().first)
        #expect(updated.comment == "new@example.com")
        #expect(updated.fingerprint == key.fingerprint, "the key itself doesn't change")
        #expect(throws: ConfigFileStore.KeyError.self) {
            try store.setComment("two\nlines", of: key, passphrase: "secret phrase")
        }
    }

    @Test func addsChangesAndRemovesAPassphrase() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try store.createKey(named: "id_test", type: .ed25519, comment: "", passphrase: "")

        try store.changePassphrase(of: key, from: nil, to: "first phrase")
        #expect(store.isPassphraseProtected(key))
        #expect(throws: ConfigFileStore.KeyError.self) {
            try store.changePassphrase(of: key, from: "wrong", to: "second phrase")
        }
        try store.changePassphrase(of: key, from: "first phrase", to: "second phrase")
        try store.changePassphrase(of: key, from: "second phrase", to: "")
        #expect(!store.isPassphraseProtected(key))
    }

    @Test func newHostWithNewKeyIsSetUpInOneGo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("Host *\n    ServerAliveInterval 60\n".utf8).write(to: configURL)
        let model = ConfigModel(store: store)
        model.reload()

        var draft = HostDraft()
        draft[.hostName] = "192.0.2.30"
        let newKey = NewKeyDraft(name: "web_laptop", comment: "test@example.com", passphrase: "a phrase", repeated: "a phrase")
        _ = try await model.addHost(named: "web", with: draft, newKey: newKey)

        let path = folder.appending(path: "web_laptop").path(percentEncoded: false)
        #expect(try String(contentsOf: configURL, encoding: .utf8) == """
        Host web
            HostName 192.0.2.30
            IdentityFile \(path)
            UseKeychain yes
            AddKeysToAgent yes
            IdentitiesOnly yes

        Host *
            ServerAliveInterval 60

        """)
        #expect(model.sshKeys.map(\.name) == ["web_laptop"])
        // The passphrase check runs in the background; give it a moment.
        for _ in 0..<50 where model.protectedKeys.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(model.protectedKeys == ["web_laptop"])
    }

    @Test func namePatternFillsInAndCleansUp() {
        #expect(KeyNaming.name(pattern: "{host}_{device}", host: "web", user: "", device: "laptop", year: 2026) == "web_laptop")
        #expect(KeyNaming.name(pattern: "{host}-{user}-{year}", host: "my host", user: "", device: "", year: 2026) == "my-host-2026")
        #expect(KeyNaming.name(pattern: "{host}_{device}", host: "", user: "", device: "macbook", year: 2026) == "macbook")
        #expect(KeyNaming.name(pattern: "../{host}", host: "x", user: "", device: "", year: 2026) == "x")
        #expect(KeyNaming.name(pattern: "{host}_{user}_{device}", host: "web", user: "", device: "laptop", year: 2026) == "web_laptop")
        #expect(KeyNaming.comment(pattern: "{account}@{device}", host: "", user: "", device: "laptop", year: 2026,
                                  account: "sam") == "sam@laptop")
        #expect(KeyNaming.comment(pattern: "{host}_{device}", host: "", user: "", device: "laptop", year: 2026,
                                  account: "sam") == "laptop", "no separator left over from an empty placeholder")
        #expect(KeyNaming.comment(pattern: "Work laptop {year}", host: "", user: "", device: "", year: 2026,
                                  account: "sam") == "Work laptop 2026")
    }
}

struct PassphraseTests {
    @Test func suggestionsLookLikeMacOSOnesAndDiffer() {
        let samples = (0..<20).map { _ in Passphrase.generate() }
        #expect(Set(samples).count == samples.count)
        for sample in samples {
            let groups = sample.split(separator: "-")
            #expect(groups.count == 3 && groups.allSatisfy { $0.count == 6 })
            #expect(sample.filter(\.isUppercase).count == 1)
        }
    }
}

import Foundation
import Testing
@testable import SSHEdit

// Made-up data only (example.com, 192.0.2.x).

struct OptionRuleTests {
    @Test func noEditableSettingRunsCommands() {
        let editable = Set(HostField.allCases.map { $0.keyword.lowercased() })
        #expect(editable.isDisjoint(with: SSHConfig.commandKeywords))
    }

    @Test(arguments: ["0", "86401", "ten", "-5"])
    func secondsMustBeInRange(value: String) {
        #expect(HostField.serverAliveInterval.problem(with: value) != nil)
        #expect(HostField.connectTimeout.problem(with: value) != nil)
    }

    @Test func acceptsNormalOptionValues() {
        #expect(HostField.serverAliveInterval.problem(with: "60") == nil)
        #expect(HostField.connectTimeout.problem(with: "10") == nil)
        #expect(HostField.proxyJump.problem(with: "jump.example.com") == nil)
        #expect(HostField.proxyJump.problem(with: "admin@192.0.2.1:2222,[2001:db8::1]:22") == nil)
    }

    @Test(arguments: ["jump; rm -rf ~", "$(whoami)", "a b", "jump|nc", "`id`", "x\nProxyCommand y"])
    func proxyJumpRefusesAnythingCommandLike(value: String) {
        #expect(HostField.proxyJump.problem(with: value) != nil)
    }
}

struct DraftSwitchTests {
    private func host(_ text: String) -> HostEntry { SSHConfig(text: text).hosts[0] }

    @Test func readsSwitchesFromTheFile() {
        let draft = HostDraft(host("Host a\n  Compression yes\n  ForwardAgent no\n  IdentitiesOnly YES\n"))
        #expect(draft.isOn(.compression))
        #expect(!draft.isOn(.forwardAgent))
        #expect(draft.isOn(.identitiesOnly))
        #expect(!draft.isOn(.useKeychain))
    }

    @Test func switchingBackRestoresTheOriginalText() {
        let entry = host("Host a\n  ForwardAgent no\n")
        var draft = HostDraft(entry)
        draft.set(.forwardAgent, on: true)
        #expect(draft[.forwardAgent] == "yes")
        draft.set(.forwardAgent, on: false)
        #expect(draft[.forwardAgent] == "no")
        #expect(!draft.hasChanges(comparedTo: entry))
    }

    @Test func switchingOffAnUnsetOptionIsNoChange() {
        let entry = host("Host a\n")
        var draft = HostDraft(entry)
        draft.set(.compression, on: true)
        draft.set(.compression, on: false)
        #expect(!draft.hasChanges(comparedTo: entry))
    }
}

@MainActor
struct OptionSavingTests {
    private let folder: URL
    private let file: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditOptionTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: "fake_config")
        try Data("Host web\n    HostName 192.0.2.10\n\nHost *\n    ServerAliveInterval 60\n".utf8).write(to: file)
    }

    private func loadedModel() -> (ConfigModel, SSHConfig) {
        let model = ConfigModel(store: ConfigFileStore(url: file))
        model.reload()
        guard case .loaded(let config) = model.state else { fatalError("fake config didn't load") }
        return (model, config)
    }

    @Test func newHostGetsAllItsFieldsInOneSave() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (model, _) = loadedModel()
        var draft = HostDraft()
        draft[editing: .hostName] = "192.0.2.20"
        draft[editing: .user] = "deploy"
        draft[editing: .port] = "2222"
        draft[editing: .identityFile] = "~/.ssh/id_example"

        _ = try model.addHost(named: "db", with: draft)

        #expect(try String(contentsOf: file, encoding: .utf8) == """
        Host web
            HostName 192.0.2.10

        Host db
            HostName 192.0.2.20
            User deploy
            Port 2222
            IdentityFile ~/.ssh/id_example

        Host *
            ServerAliveInterval 60

        """)
    }

    @Test func optionsPassTheSSHCheckAndCanBeRemovedAgain() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (model, config) = loadedModel()
        var draft = HostDraft(config.hosts[0])
        draft.set(.useKeychain, on: true)
        draft.set(.addKeysToAgent, on: true)
        draft.set(.identitiesOnly, on: true)
        draft[editing: .connectTimeout] = "10"
        draft[editing: .proxyJump] = "jump.example.com"

        // Saving runs the real ssh -G check, so this also proves ssh accepts these lines.
        try model.save(draft, for: config.hosts[0])
        let text = try String(contentsOf: file, encoding: .utf8)
        for line in ["UseKeychain yes", "AddKeysToAgent yes", "IdentitiesOnly yes", "ConnectTimeout 10", "ProxyJump jump.example.com"] {
            #expect(text.contains("    \(line)\n"))
        }

        guard case .loaded(let saved) = model.state else { Issue.record("not reloaded"); return }
        var off = HostDraft(saved.hosts[0])
        for field in [HostField.useKeychain, .addKeysToAgent, .identitiesOnly] { off.set(field, on: false) }
        off[editing: .connectTimeout] = ""
        off[editing: .proxyJump] = ""
        try model.save(off, for: saved.hosts[0])
        #expect(try String(contentsOf: file, encoding: .utf8)
            == "Host web\n    HostName 192.0.2.10\n\nHost *\n    ServerAliveInterval 60\n")
    }
}

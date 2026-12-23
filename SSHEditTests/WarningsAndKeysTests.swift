import Foundation
import Testing
@testable import SSHEdit

// Made-up data only. Key "files" here are empty placeholders, never real keys.

struct WarningTests {
    private func warnings(_ text: String) -> [String] {
        let config = SSHConfig(text: text)
        return config.warnings(for: config.hosts[0]).map(\.setting)
    }

    @Test func flagsRiskySettings() {
        let text = """
        Host risky
            HostName 192.0.2.10
            ForwardAgent yes
            ProxyCommand nc %h %p
            LocalCommand echo hi
            PermitLocalCommand yes
            StrictHostKeyChecking no
            UserKnownHostsFile /dev/null
            ForwardX11Trusted yes
            GSSAPIDelegateCredentials yes
            HostKeyAlgorithms +ssh-rsa
            Ciphers aes128-ctr,3des-cbc
        """
        #expect(warnings(text) == [
            "ForwardAgent", "ProxyCommand", "LocalCommand", "PermitLocalCommand", "StrictHostKeyChecking",
            "UserKnownHostsFile", "ForwardX11Trusted", "GSSAPIDelegateCredentials", "HostKeyAlgorithms", "Ciphers",
        ])
    }

    @Test func quietForSafeSettings() {
        let text = """
        Host safe
            HostName 192.0.2.10
            ForwardAgent no
            StrictHostKeyChecking accept-new
            UserKnownHostsFile ~/.ssh/known_hosts
            HostKeyAlgorithms -ssh-rsa
            PubkeyAcceptedAlgorithms rsa-sha2-512,ssh-ed25519
            PermitLocalCommand no
        """
        #expect(warnings(text).isEmpty)
    }

    @Test func keepsTheFilesSpellingAndOnlyLooksAtThatHost() {
        let config = SSHConfig(text: "Host a\n  forwardagent=yes\nHost b\n  ForwardAgent yes\n")
        #expect(config.warnings(for: config.hosts[0]).map(\.setting) == ["forwardagent"])
        #expect(config.warnings(for: config.hosts[1]).count == 1)
    }
}

struct KeyFileTests {
    @Test func listsKeysByTheirPubFilesOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditKeyTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Empty placeholder files: the store must only look at names.
        for name in ["id_work", "id_work.pub", "id_home", "id_home.pub", "orphan.pub", "fake_config", "known_hosts"] {
            FileManager.default.createFile(atPath: folder.appending(path: name).path(), contents: Data())
        }

        let keys = ConfigFileStore(url: folder.appending(path: "fake_config")).keyFiles()
        #expect(keys.map(\.name) == ["id_home", "id_work"], "orphan.pub has no private half, so it's left out")
        #expect(keys.first?.path.hasSuffix("/id_home") == true)
    }
}

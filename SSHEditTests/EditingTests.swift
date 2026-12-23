import Foundation
import Testing
@testable import SSHEdit

// Made-up data only (example.com, 192.0.2.x).

private let sample = """
# Fake config for tests only
Host web
    HostName 192.0.2.10
    User deploy   # who logs in
    IdentityFile ~/.ssh/id_web
    IdentityFile ~/.ssh/id_backup

Host=db
\tHostName = db.example.com
  ForwardAgent no

# comment before the last block
Host *
    ServerAliveInterval 60

"""

private func lineDifferences(_ before: String, _ after: String) -> [String] {
    let old = SSHConfig(text: before).lines.map(\.text)
    let new = SSHConfig(text: after).lines.map(\.text)
    return new.difference(from: old).map {
        switch $0 {
        case .insert(_, let line, _): "+ \(line)"
        case .remove(_, let line, _): "- \(line)"
        }
    }
}

struct EditingTests {
    private func host(_ config: SSHConfig, _ title: String) -> HostEntry {
        config.hosts.first { $0.title == title }!
    }

    @Test func changingAValueTouchesOnlyThatLineAndKeepsItsComment() throws {
        var config = SSHConfig(text: sample)
        try config.set(.user, to: "admin", inHost: host(config, "web").id)
        #expect(lineDifferences(sample, config.text) == ["-     User deploy   # who logs in", "+     User admin   # who logs in"])
        #expect(host(config, "web").user == "admin")
    }

    @Test func keepsOddSpacingAndEqualsSyntax() throws {
        var config = SSHConfig(text: sample)
        try config.set(.hostName, to: "192.0.2.20", inHost: host(config, "db").id)
        #expect(lineDifferences(sample, config.text) == ["- \tHostName = db.example.com", "+ \tHostName = 192.0.2.20"])
    }

    @Test func addsAMissingSettingInsideTheBlockWithItsIndent() throws {
        var config = SSHConfig(text: sample)
        try config.set(.port, to: "2222", inHost: host(config, "web").id)
        #expect(lineDifferences(sample, config.text) == ["+     Port 2222"])
        let web = host(config, "web")
        #expect(web.port == "2222")
        #expect(config.lines[web.lineRange.upperBound - 2].text == "    Port 2222", "goes before the blank line")
    }

    @Test func clearingRemovesTheLine() throws {
        var config = SSHConfig(text: sample)
        try config.set(.hostName, to: "", inHost: host(config, "db").id)
        #expect(lineDifferences(sample, config.text) == ["- \tHostName = db.example.com"])
        #expect(host(config, "db").hostName == nil)
    }

    @Test func clearingAMissingSettingChangesNothing() throws {
        var config = SSHConfig(text: sample)
        try config.set(.port, to: "", inHost: host(config, "web").id)
        #expect(config.text == sample)
    }

    @Test func onlyTheFirstIdentityFileIsEdited() throws {
        var config = SSHConfig(text: sample)
        try config.set(.identityFile, to: "~/.ssh/id_new", inHost: host(config, "web").id)
        #expect(host(config, "web").identityFiles == ["~/.ssh/id_new", "~/.ssh/id_backup"])
    }

    @Test func pathsWithSpacesAreQuoted() throws {
        var config = SSHConfig(text: sample)
        try config.set(.identityFile, to: "~/.ssh/my key", inHost: host(config, "web").id)
        #expect(config.text.contains("    IdentityFile \"~/.ssh/my key\"\n"))
        #expect(host(config, "web").identityFiles.first == "~/.ssh/my key")
    }

    @Test(arguments: [
        "evil.example.com\nProxyCommand nc 192.0.2.66 22",
        "evil.example.com\rProxyCommand x",
        "host # hidden",
        "\"quoted\"",
        "two words",
    ])
    func refusesValuesThatCouldSmuggleSettings(value: String) {
        var config = SSHConfig(text: sample)
        #expect(throws: EditError.self) { try config.set(.hostName, to: value, inHost: config.hosts[0].id) }
        #expect(config.text == sample)
    }

    @Test(arguments: ["0", "65536", "+22", "22a", "", "١٢"])
    func portMustBeANumberInRange(value: String) {
        let problem = HostField.port.problem(with: value)
        #expect(value.isEmpty ? problem == nil : problem != nil)
    }

    @Test func acceptsNormalValues() {
        #expect(HostField.port.problem(with: "2222") == nil)
        #expect(HostField.hostName.problem(with: "web.example.com") == nil)
        #expect(HostField.user.problem(with: "deploy") == nil)
        #expect(HostField.identityFile.problem(with: "~/Library/My Keys/id_web") == nil)
    }

    @Test func newLinesUseTheFilesLineEndings() throws {
        let text = "Host a\r\n  HostName a.example.com\r\n"
        var config = SSHConfig(text: text)
        try config.set(.user, to: "deploy", inHost: config.hosts[0].id)
        #expect(config.text == "Host a\r\n  HostName a.example.com\r\n  User deploy\r\n")
    }

    @Test func keepsMissingFinalNewline() throws {
        var config = SSHConfig(text: "Host a\n  HostName a.example.com")
        try config.set(.port, to: "22", inHost: config.hosts[0].id)
        #expect(config.text == "Host a\n  HostName a.example.com\n  Port 22")

        try config.set(.port, to: "", inHost: config.hosts[0].id)
        #expect(config.text == "Host a\n  HostName a.example.com")
    }

    @Test func addingToAnEmptyHostUsesDefaultIndent() throws {
        var config = SSHConfig(text: "Host bare\n\nHost other\n")
        try config.set(.hostName, to: "192.0.2.5", inHost: config.hosts[0].id)
        #expect(config.text == "Host bare\n    HostName 192.0.2.5\n\nHost other\n")
    }

    @Test func unknownHostIsAnError() {
        var config = SSHConfig(text: sample)
        #expect(throws: EditError.hostNotFound) { try config.set(.user, to: "x", inHost: 999) }
    }
}

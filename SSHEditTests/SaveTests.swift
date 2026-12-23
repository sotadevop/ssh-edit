import Foundation
import Testing
@testable import SSHEdit

// Made-up data in a throwaway folder; no Include lines, so ssh reads nothing else.

private let original = """
Host web
    HostName 192.0.2.10
    User deploy

"""

struct SaveTests {
    private let folder: URL
    private let file: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditSaveTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: "fake_config")
        try Data(original.utf8).write(to: file)
    }

    private func contents(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func backups() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path()).filter { $0.contains(".backup-") }.sorted()
    }

    private func edited() throws -> (old: SSHConfig, new: SSHConfig) {
        let old = SSHConfig(text: original)
        var new = old
        try new.set(.user, to: "admin", inHost: old.hosts[0].id)
        return (old, new)
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func savesBacksUpAndKeepsItOwnerOnly() throws {
        defer { cleanUp() }
        let (old, new) = try edited()
        try ConfigFileStore(url: file).save(new, replacing: old)

        #expect(try contents(file) == new.text)
        let saved = try backups()
        #expect(saved.count == 1)
        #expect(try contents(folder.appending(path: saved[0])) == original)

        for path in [file.path(), folder.appending(path: saved[0]).path()] {
            let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(permissions == 0o600)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).allSatisfy { !$0.contains("sshedit-") },
                "no temporary file left behind")
    }

    @Test func refusesWhenTheFileChangedOutsideTheApp() throws {
        defer { cleanUp() }
        let (old, new) = try edited()
        let outside = original + "Host added-elsewhere\n"
        try Data(outside.utf8).write(to: file)

        #expect(throws: ConfigFileStore.SaveError.self) { try ConfigFileStore(url: file).save(new, replacing: old) }
        #expect(try contents(file) == outside)
        #expect(try backups().isEmpty)
    }

    @Test func leavesTheFileAloneWhenSSHRejectsIt() throws {
        defer { cleanUp() }
        let broken = SSHConfig(text: original + "NotARealOption yes\n")
        #expect(throws: ConfigFileStore.SaveError.self) {
            try ConfigFileStore(url: file).save(broken, replacing: SSHConfig(text: original))
        }
        #expect(try contents(file) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).allSatisfy { !$0.contains("sshedit-") })
    }

    @Test func savesThroughASymlinkAndKeepsTheLink() throws {
        defer { cleanUp() }
        let link = folder.appending(path: "linked_config")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let (old, new) = try edited()

        try ConfigFileStore(url: link).save(new, replacing: old)

        let type = try FileManager.default.attributesOfItem(atPath: link.path())[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
        #expect(try contents(file) == new.text)
    }

    @Test func keepsOnlyTheNewestBackups() throws {
        defer { cleanUp() }
        let store = ConfigFileStore(url: file)
        var current = SSHConfig(text: original)
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        for round in 0..<(ConfigFileStore.backupsToKeep + 3) {
            var next = current
            try next.set(.port, to: String(2200 + round), inHost: current.hosts[0].id)
            try store.save(next, replacing: current, now: start.addingTimeInterval(Double(round) * 60))
            current = next
        }

        let saved = try backups()
        #expect(saved.count == ConfigFileStore.backupsToKeep)
        // The oldest three (ports never set / 2200 / 2201) were pruned; the newest holds port 2211.
        #expect(try contents(folder.appending(path: saved.last!)).contains("Port 2211"))
    }

    @Test @MainActor func windowSavePathWritesOnlyChangedFields() throws {
        defer { cleanUp() }
        let model = ConfigModel(store: ConfigFileStore(url: file))
        model.reload()
        guard case .loaded(let config) = model.state else { Issue.record("not loaded"); return }

        var draft = HostDraft(config.hosts[0])
        draft[editing: .port] = " 2222 "
        try model.save(draft, for: config.hosts[0])

        #expect(try contents(file) == original.replacingOccurrences(of: "User deploy\n", with: "User deploy\n    Port 2222\n"))
        guard case .loaded(let reloaded) = model.state else { Issue.record("not reloaded"); return }
        #expect(reloaded.hosts[0].port == "2222")
    }
}

import Foundation
import Testing
@testable import SSHEdit

// Made-up data only (example.com, 192.0.2.x).

@MainActor
struct ReviewTests {
    private let folder: URL
    private let file: URL
    private let original = "Host web\n    HostName 192.0.2.10\n    User deploy\n"

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "SSHEditReviewTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: "fake_config")
        try Data(original.utf8).write(to: file)
    }

    @Test func reviewShowsTheExactLinesAndWritesNothing() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ConfigModel(store: ConfigFileStore(url: file))
        model.reload()
        guard case .loaded(let config) = model.state else { Issue.record("not loaded"); return }

        var draft = HostDraft(config.hosts[0])
        draft[editing: .user] = "admin"
        draft[editing: .port] = "2222"
        let pending = try model.prepareSave(draft, for: config.hosts[0])

        #expect(pending.changes.map { "\($0.kind == .removed ? "-" : "+")\($0.text)" } == [
            "-    User deploy", "+    User admin", "+    Port 2222",
        ])
        #expect(try String(contentsOf: file, encoding: .utf8) == original, "nothing written before confirming")

        try model.confirm(pending)
        #expect(try String(contentsOf: file, encoding: .utf8) == "Host web\n    HostName 192.0.2.10\n    User admin\n    Port 2222\n")
    }
}

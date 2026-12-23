import Foundation

/// A `Match` block: settings that apply only when its conditions hold, for example
/// "Match host web user admin". SSHEdit shows these but never changes them, because
/// a condition can run a command (`exec`).
nonisolated struct MatchBlock: Identifiable, Equatable, Sendable {
    struct Setting: Equatable, Sendable {
        /// As written in the file, for example "ForwardAgent".
        let keyword: String
        let value: String
    }

    /// Index of the `Match` line; unique while the file is unchanged.
    let id: Int
    /// The conditions as written, for example "host web user admin".
    let conditions: String
    var settings: [Setting]
}

extension SSHConfig {
    /// Every `Match` block, in file order.
    var matchBlocks: [MatchBlock] {
        var blocks: [MatchBlock] = []
        var open: MatchBlock?
        for (index, line) in lines.enumerated() {
            switch line.keyword {
            case "match":
                if let open { blocks.append(open) }
                open = MatchBlock(id: index, conditions: line.rawValue, settings: [])
            case "host":
                if let open { blocks.append(open) }
                open = nil
            case let keyword?:
                let written = line.valuePrefix.trimmingCharacters(in: CharacterSet(charactersIn: " \t="))
                open?.settings.append(.init(keyword: written.isEmpty ? keyword : written, value: line.rawValue))
            case nil:
                break
            }
        }
        if let open { blocks.append(open) }
        return blocks
    }

    /// The patterns of every `Include` line, as written, for example "~/.ssh/config.d/*".
    var includePatterns: [String] {
        lines.filter { $0.keyword == "include" }.flatMap(\.arguments)
    }
}

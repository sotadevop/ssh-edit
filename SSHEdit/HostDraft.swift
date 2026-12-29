import Foundation

/// The editable settings of one host, as the user is typing them.
struct HostDraft: Equatable {
    /// The names on the Host line as typed, like "web" or "web web-old".
    var name = ""
    private var values: [HostField: String]
    /// What the file said when editing started, so switching a switch back
    /// restores the exact original text (for example "no") instead of a change.
    private let original: [HostField: String]

    init(_ host: HostEntry) {
        var values: [HostField: String] = [:]
        for field in HostField.allCases {
            values[field] = field == .identityFile
                ? host.identityFiles.first ?? ""
                : host.value(for: field.keyword) ?? ""
        }
        self.values = values
        original = values
        name = host.title
    }

    /// An empty draft for a new host.
    init() {
        values = [:]
        original = [:]
    }

    /// Surrounding spaces are never meaningful here, so they are ignored.
    subscript(field: HostField) -> String {
        get { (values[field] ?? "").trimmingCharacters(in: .whitespaces) }
        set { values[field] = newValue }
    }

    /// The raw text for the text field, so typing a space isn't undone mid-word.
    subscript(editing field: HostField) -> String {
        get { values[field] ?? "" }
        set { values[field] = newValue }
    }

    /// On means anything but "no" (ForwardAgent may also name an agent socket).
    /// Without its own setting, the host follows what it inherits, for example from Host *.
    func isOn(_ field: HostField, inherited: String? = nil) -> Bool {
        let own = self[field]
        return Self.isOn(own.isEmpty ? inherited ?? "" : own)
    }

    /// Writes as little as possible: the original text if it already says the same,
    /// nothing if the inherited value already does, otherwise "yes" or "no".
    mutating func set(_ field: HostField, on: Bool, inherited: String? = nil) {
        let before = original[field] ?? ""
        if !before.isEmpty, Self.isOn(before) == on {
            values[field] = before
        } else if Self.isOn(inherited ?? "") == on {
            values[field] = ""
        } else {
            values[field] = on ? "yes" : "no"
        }
    }

    private static func isOn(_ value: String) -> Bool {
        !value.isEmpty && value.lowercased() != "no"
    }

    /// The names, one per word; extra spaces don't count as a change.
    var names: [String] { name.split(whereSeparator: \.isWhitespace).map(String.init) }

    var isValid: Bool {
        HostField.allCases.allSatisfy { $0.problem(with: self[$0]) == nil }
    }

    func hasChanges(comparedTo host: HostEntry) -> Bool {
        let saved = HostDraft(host)
        return names != saved.names || HostField.allCases.contains { self[$0] != saved[$0] }
    }
}

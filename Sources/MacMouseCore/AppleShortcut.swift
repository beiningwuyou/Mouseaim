import Foundation

/// "shortcuts list --show-identifiers" ends each line with the shortcut's UUID.
/// Use that ID for execution so identical names and later renames are unambiguous.
public struct AppleShortcut: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public static func parse(_ output: String) -> [Self] {
        var seen = Set<UUID>()
        return output.split(whereSeparator: \.isNewline).compactMap { line -> Self? in
            guard line.last == ")", let start = line.lastIndex(of: "("),
                  let uuid = UUID(uuidString: String(line[line.index(after: start)...].dropLast())) else { return nil }
            let title = line[..<start].trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty, seen.insert(uuid).inserted else { return nil }
            return Self(id: uuid.uuidString, name: title)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

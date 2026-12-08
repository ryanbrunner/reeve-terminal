import Foundation

/// What a card written on the new card page is first told: its name, the
/// brief under it, and the files it points Claude at, as `@` mentions.
public enum Brief {
    /// The first prompt for a card named `title`, with `brief` and `files`.
    /// With neither, it is just the name, as a card named on the board is.
    public static func prompt(title: String, brief: String, files: [String] = []) -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let brief = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [title]
        if !brief.isEmpty { parts.append(brief) }
        if !files.isEmpty { parts.append((["References:"] + files.map { "@" + $0 }).joined(separator: "\n")) }
        return parts.joined(separator: "\n\n")
    }

    /// `path` as Claude would name it from `repo`: relative inside it,
    /// absolute anywhere else.
    public static func mention(_ path: String, in repo: String) -> String {
        let root = URL(fileURLWithPath: repo).standardizedFileURL.path
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : full
    }

    /// The sections the page's buttons add to a brief, in order.
    public static let sections = ["Goal", "Context", "Done when", "Out of scope", "Notes"]

    /// `brief` with a `## section` heading added at the end, on its own line.
    public static func adding(_ section: String, to brief: String) -> String {
        let trimmed = brief.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return (trimmed.isEmpty ? "" : trimmed + "\n\n") + "## \(section)\n"
    }
}

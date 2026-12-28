import Foundation

/// One line in an exported crawl log. The caller formats the date text.
public struct LogExportEntry: Equatable, Sendable {
    public var dateText: String
    public var kind: String
    public var site: String
    public var message: String

    public init(dateText: String, kind: String, site: String, message: String) {
        self.dateText = dateText
        self.kind = kind
        self.site = site
        self.message = message
    }
}

/// Builds a plain text file from the crawl log.
public enum LogExporter {
    public static let title = "WebFind crawl log"

    /// Returns the log as plain text. `entries` are in the order the log
    /// stores them (oldest first); the text lists the newest entry first.
    /// Each entry is one line: date, kind, site and message.
    public static func text(entries: [LogExportEntry], exportedAt: String) -> String {
        var lines: [String] = []
        lines.append(title)
        lines.append("Exported: \(oneLine(exportedAt))")
        lines.append("Entries: \(entries.count) (newest first)")
        lines.append(String(repeating: "-", count: 60))
        for entry in entries.reversed() {
            var parts = [oneLine(entry.dateText)]
            let kind = oneLine(entry.kind)
            if !kind.isEmpty { parts.append("[\(kind)]") }
            let site = oneLine(entry.site)
            parts.append(site.isEmpty ? "-" : site)
            parts.append(oneLine(entry.message))
            lines.append(parts.joined(separator: "  "))
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// Keeps one log entry on one line, even if the message has line breaks.
    static func oneLine(_ value: String) -> String {
        value
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

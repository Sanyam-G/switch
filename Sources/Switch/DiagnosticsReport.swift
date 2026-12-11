import Foundation

/// The text Copy diagnostics puts on the pasteboard (#211, #198, #217). Foundation only, so it can be
/// checked outside the app. Nothing in it names a window or a typed key; Diagnostics gathers only counts and states.
struct DiagnosticsReport {
    struct Section {
        let title: String
        let rows: [(String, String)]
    }

    static let logLimit = 200

    var generatedAt: Date
    var sections: [Section]
    var logLines: [String]
    /// Said in place of log lines when there are none, or when the log couldn't be read.
    var logNote: String?

    /// Fenced, so it pastes into a GitHub issue as one monospaced block.
    var text: String {
        var out = ["```", "Switch diagnostics, \(Self.stamp(generatedAt, format: "yyyy-MM-dd HH:mm:ss ZZZZZ"))"]
        for section in sections where !section.rows.isEmpty {
            out.append("")
            out.append(section.title)
            let width = section.rows.map(\.0.count).max() ?? 0
            for (key, value) in section.rows {
                out.append("  " + (key + ":").padding(toLength: width + 1, withPad: " ", startingAt: 0) + " " + value)
            }
        }
        out.append("")
        out.append("Log (last \(Self.logLimit) Switch lines since launch)")
        if let logNote { out.append("  " + logNote) }
        out.append(contentsOf: logLines.map { "  " + $0 })
        out.append("```")
        return out.joined(separator: "\n") + "\n"
    }

    /// One log entry on one line: a message with line breaks can't make the report look like it has more entries.
    static func line(date: Date, level: String, category: String, message: String) -> String {
        let flat = message.split(whereSeparator: \.isNewline).joined(separator: " ")
        return "\(stamp(date, format: "MM-dd HH:mm:ss.SSS")) \(level) \(category): \(flat)"
    }

    /// The last `limit` elements, keeping only that many in memory however long the sequence is.
    static func tail<S: Sequence>(_ sequence: S, limit: Int) -> [S.Element] {
        guard limit > 0 else { return [] }
        var ring: [S.Element] = []
        ring.reserveCapacity(limit)
        var next = 0
        for element in sequence {
            if ring.count < limit {
                ring.append(element)
            } else {
                ring[next] = element
                next = (next + 1) % limit
            }
        }
        return Array(ring[next...] + ring[..<next])
    }

    static func yesNo(_ value: Bool) -> String { value ? "yes" : "no" }

    static func onOff(_ value: Bool) -> String { value ? "on" : "off" }

    private static func stamp(_ date: Date, format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f.string(from: date)
    }
}

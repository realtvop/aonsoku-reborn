import Foundation

/// Parses the dates Subsonic servers send.
enum SubsonicDate {
    // `ISO8601DateFormatter` is thread-safe, and these are never changed
    // after creation.
    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let fullDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        return formatter
    }()

    /// RFC 3339 timestamps with any number of fractional digits (Go servers
    /// send nanoseconds), timestamps without a zone (read as UTC) and plain
    /// `yyyy-MM-dd` dates (UTC midnight).
    static func parse(_ value: String) -> Date? {
        let text = value.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        guard let separator = text.firstIndex(where: { $0 == "T" || $0 == "t" || $0 == " " }) else {
            return fullDateFormatter.date(from: text)
        }

        let day = text[..<separator]
        var time = text[text.index(after: separator)...]
        var zone = "Z"
        if time.last == "Z" || time.last == "z" {
            time = time.dropLast()
        } else if let sign = time.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            zone = String(time[sign...])
            time = time[..<sign]
            if zone.count == 5 {
                zone.insert(":", at: zone.index(zone.startIndex, offsetBy: 3))
            } else if zone.count == 3 {
                zone += ":00"
            }
        }
        var fraction = "000"
        if let dot = time.firstIndex(where: { $0 == "." || $0 == "," }) {
            let digits = time[time.index(after: dot)...].prefix(3)
            fraction = digits.padding(toLength: 3, withPad: "0", startingAt: 0)
            time = time[..<dot]
        }
        return timestampFormatter.date(from: "\(day)T\(time).\(fraction)\(zone)")
    }
}

import Foundation

enum ProjectDateFormatting {
    static func format(_ dateString: String) -> String {
        guard let date = parse(dateString) else { return dateString }
        return DateFormatter.projectDisplay.string(from: date)
    }

    static func formatDay(_ dateString: String) -> String {
        guard let date = parse(dateString) else { return dateString }
        return DateFormatter.projectDay.string(from: date)
    }

    static func formatOptional(_ dateString: String?) -> String {
        guard let dateString, !dateString.isEmpty else { return "Never" }
        return format(dateString)
    }

    private static func parse(_ value: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: value) {
            return date
        }
        let sqlite = DateFormatter()
        sqlite.dateFormat = "yyyy-MM-dd HH:mm:ss"
        sqlite.locale = Locale(identifier: "en_US_POSIX")
        return sqlite.date(from: value)
    }
}

private extension DateFormatter {
    static let projectDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        return formatter
    }()

    static let projectDisplay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()
}

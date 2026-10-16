import Foundation

enum ProjectsViewMode: String, CaseIterable {
    case grid
    case list
}

enum ProjectsSortKey: String, CaseIterable {
    case lastOpened
    case name
    case created
}

enum ProjectsFilterKey: String, CaseIterable {
    case all
    case recent
    case projects
    case workspaces
}

enum ProjectsPagePreferences {
    private static let prefix = "projectsPage."

    static var viewMode: ProjectsViewMode {
        get { read("viewMode", default: .grid, allowed: ProjectsViewMode.allCases) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: prefix + "viewMode") }
    }

    static var sortKey: ProjectsSortKey {
        get { read("sortKey", default: .lastOpened, allowed: ProjectsSortKey.allCases) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: prefix + "sortKey") }
    }

    static var filterKey: ProjectsFilterKey {
        get { read("filterKey", default: .all, allowed: ProjectsFilterKey.allCases) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: prefix + "filterKey") }
    }

    private static func read<T: RawRepresentable>(
        _ key: String,
        default defaultValue: T,
        allowed: [T]
    ) -> T where T.RawValue == String {
        guard let raw = UserDefaults.standard.string(forKey: prefix + key),
              let value = T(rawValue: raw),
              allowed.contains(where: { $0.rawValue == value.rawValue })
        else {
            return defaultValue
        }
        return value
    }

    private static func contains<T: RawRepresentable>(_ allowed: [T], _ value: T) -> Bool where T.RawValue == String {
        allowed.contains { $0.rawValue == value.rawValue }
    }
}

enum ProjectTypeColors {
    static func color(for projectType: String?) -> String {
        switch projectType {
        case "Next.js": "#ffffff"
        case "React": "#61dafb"
        case "Vue": "#42b883"
        case "Vite": "#a78bfa"
        case "Electron": "#93c5fd"
        case "Node.js": "#86efac"
        case "WordPress": "#60a5fa"
        case "PHP": "#c4b5fd"
        case "Python", "Django": "#fbbf24"
        case "Rust": "#f97316"
        case "Go": "#38bdf8"
        default: "#a78bfa"
        }
    }
}

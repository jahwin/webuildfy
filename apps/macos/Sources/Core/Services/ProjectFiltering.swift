import Foundation

enum ProjectFiltering {
    static func filter(
        _ projects: [Project],
        query: String,
        filter: ProjectsFilterKey
    ) -> [Project] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sevenDaysAgo = Date().addingTimeInterval(-7 * 24 * 60 * 60)

        return projects.filter { project in
            if filter == .projects, project.isWorkspace {
                return false
            }
            if filter == .workspaces, !project.isWorkspace {
                return false
            }
            if filter == .recent {
                guard let lastOpenedAt = project.lastOpenedAt,
                      let date = parseDate(lastOpenedAt),
                      date >= sevenDaysAgo
                else {
                    return false
                }
            }

            guard !normalizedQuery.isEmpty else { return true }

            let haystack = [
                ProjectDisplayLogic.displayName(for: project),
                project.name,
                project.path,
                project.projectType ?? "",
            ]
            .joined(separator: " ")
            .lowercased()

            return haystack.contains(normalizedQuery)
        }
    }

    static func sort(_ projects: [Project], sortKey: ProjectsSortKey) -> [Project] {
        projects.sorted { left, right in
            if left.isPinned != right.isPinned {
                return left.isPinned && !right.isPinned
            }

            switch sortKey {
            case .name:
                return ProjectDisplayLogic.displayName(for: left)
                    .localizedCaseInsensitiveCompare(ProjectDisplayLogic.displayName(for: right)) == .orderedAscending
            case .created:
                return parseDate(left.createdAt) ?? .distantPast > parseDate(right.createdAt) ?? .distantPast
            case .lastOpened:
                let leftOpened = parseDate(left.lastOpenedAt ?? "") ?? .distantPast
                let rightOpened = parseDate(right.lastOpenedAt ?? "") ?? .distantPast
                if leftOpened != rightOpened {
                    return leftOpened > rightOpened
                }
                return parseDate(left.createdAt) ?? .distantPast > parseDate(right.createdAt) ?? .distantPast
            }
        }
    }

    static func mostRecentlyOpened(in projects: [Project]) -> Project? {
        projects.max { left, right in
            let leftDate = parseDate(left.lastOpenedAt ?? "") ?? .distantPast
            let rightDate = parseDate(right.lastOpenedAt ?? "") ?? .distantPast
            return leftDate < rightDate
        }
    }

    private static func parseDate(_ value: String) -> Date? {
        if value.isEmpty { return nil }
        if let date = ISO8601DateFormatter().date(from: value) { return date }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.date(from: value)
    }
}

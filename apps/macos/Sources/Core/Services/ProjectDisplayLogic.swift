import Foundation

enum ProjectDisplayLogic {
    static func displayName(for project: Project) -> String {
        if project.isWorkspace,
           let workspaceName = project.workspace?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !workspaceName.isEmpty {
            return workspaceName
        }
        if let displayName = project.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !displayName.isEmpty {
            return displayName
        }
        let trimmed = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return project.path
    }

    static func primaryProjectId(for project: Project) -> Int {
        project.workspace?.projects.first?.id ?? project.id
    }

    static func displayProjects(_ projects: [Project]) -> [Project] {
        projects.filter { project in
            if !project.isWorkspace {
                return true
            }
            return project.id == primaryProjectId(for: project)
        }
    }

    static func findProject(by id: Int, in projects: [Project]) -> Project? {
        projects.first { $0.id == id }
    }
}

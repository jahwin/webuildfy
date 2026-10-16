import Foundation

enum GitSummaryService {
    static func summary(for folderPath: String) -> ProjectGitSummary {
        do {
            let status = try GitManagementService.loadStatus(folderPath: folderPath, gitRootOverride: nil)
            return ProjectGitSummary(
                isRepo: status.isRepo,
                branch: status.branch,
                changeCount: status.changeCount,
                hasChanges: status.hasChanges
            )
        } catch {
            let gitDir = (folderPath as NSString).appendingPathComponent(".git")
            if FileManager.default.fileExists(atPath: gitDir) {
                return ProjectGitSummary(isRepo: true, branch: nil, changeCount: 0, hasChanges: false)
            }
            return ProjectGitSummary(isRepo: false, branch: nil, changeCount: 0, hasChanges: false)
        }
    }
}

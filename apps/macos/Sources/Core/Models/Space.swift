import Foundation

struct Space: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    let imagePath: String?
    let projectCount: Int
    let createdAt: String
    let updatedAt: String
}

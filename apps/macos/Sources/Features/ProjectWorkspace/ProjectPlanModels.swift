import Foundation

enum ProjectPlanNodeKind: String, Codable, CaseIterable, Sendable {
    case goal
    case page
    case task

    var label: String { rawValue.capitalized }

    static func normalize(_ value: String) -> ProjectPlanNodeKind? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "goal", "goals", "objective", "objectives": .goal
        case "page", "pages", "screen", "screens", "feature", "features": .page
        case "task", "tasks", "decision", "decisions": .task
        default: nil
        }
    }
}

enum ProjectPlanRunStatus: String, Codable, Sendable {
    case idle
    case queued
    case running
    case done
    case error
}

struct ProjectPlanNode: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var kind: ProjectPlanNodeKind
    var title: String
    var subtitle: String
    var x: Double
    var y: Double
}

struct ProjectPlanWire: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var from: String
    var to: String
}

struct ProjectPlanCanvas: Codable, Equatable, Sendable {
    var nodes: [ProjectPlanNode]
    var wires: [ProjectPlanWire]

    static let empty = ProjectPlanCanvas(nodes: [], wires: [])
}

/// All gestures and wires use the fixed canvas coordinate space, independent of a moving card.
struct ProjectPlanCanvasGeometry {
    static let nodeSize = CGSize(width: 228, height: 112)
    var viewport: CGSize
    var scale: Double

    func zoomed(to requestedScale: Double, around anchor: CGPoint) -> Self {
        let nextScale = min(1.7, max(0.45, requestedScale))
        let ratio = nextScale / scale
        return Self(
            viewport: CGSize(
                width: anchor.x - (anchor.x - viewport.width) * ratio,
                height: anchor.y - (anchor.y - viewport.height) * ratio
            ),
            scale: nextScale
        )
    }

    func center(of node: ProjectPlanNode) -> CGPoint {
        screenPoint(x: node.x + Self.nodeSize.width / 2, y: node.y + Self.nodeSize.height / 2)
    }

    func input(of node: ProjectPlanNode) -> CGPoint {
        screenPoint(x: node.x, y: node.y + Self.nodeSize.height / 2)
    }

    func output(of node: ProjectPlanNode) -> CGPoint {
        screenPoint(x: node.x + Self.nodeSize.width, y: node.y + Self.nodeSize.height / 2)
    }

    func movedOrigin(of node: ProjectPlanNode, translation: CGSize) -> CGPoint {
        CGPoint(x: node.x + translation.width / scale, y: node.y + translation.height / scale)
    }

    func connectionTarget(at point: CGPoint, excluding source: String?, nodes: [ProjectPlanNode]) -> String? {
        let candidates = nodes.filter { $0.id != source }
        // Prefer the input dot; keep its catch radius usable even when zoomed out.
        if let nearest = candidates.min(by: {
            distance(point, input(of: $0)) < distance(point, input(of: $1))
        }), distance(point, input(of: nearest)) <= max(18, 14 * scale) {
            return nearest.id
        }
        return candidates.reversed().first { node in
            CGRect(
                x: viewport.width + node.x * scale,
                y: viewport.height + node.y * scale,
                width: Self.nodeSize.width * scale,
                height: Self.nodeSize.height * scale
            ).contains(point)
        }?.id
    }

    private func screenPoint(x: Double, y: Double) -> CGPoint {
        CGPoint(x: viewport.width + x * scale, y: viewport.height + y * scale)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }
}

struct ProjectPlanImplementationState: Equatable, Sendable {
    var isImplementing = false
    var isStopping = false
    var activeNodeId: String?
    var statuses: [String: ProjectPlanRunStatus] = [:]
    var current = 0
    var total = 0
    var error: String?
}

enum ProjectPlanStore {
    private static let canvasPrefix = "webuildfy.project-plan.canvas."
    private static let draftPrefix = "webuildfy.project-plan.draft."
    private static let runPrefix = "webuildfy.project-plan.run."

    static func loadCanvas(projectId: Int) -> ProjectPlanCanvas {
        decode(ProjectPlanCanvas.self, key: canvasPrefix + String(projectId)) ?? .empty
    }

    static func saveCanvas(_ canvas: ProjectPlanCanvas, projectId: Int) {
        encode(canvas, key: canvasPrefix + String(projectId))
    }

    static func loadDraft(projectId: Int) -> String {
        UserDefaults.standard.string(forKey: draftPrefix + String(projectId)) ?? ""
    }

    static func saveDraft(_ value: String, projectId: Int) {
        let key = draftPrefix + String(projectId)
        if value.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    static func loadRunStatuses(projectId: Int) -> [String: ProjectPlanRunStatus] {
        decode([String: ProjectPlanRunStatus].self, key: runPrefix + String(projectId)) ?? [:]
    }

    static func saveRunStatuses(_ statuses: [String: ProjectPlanRunStatus], projectId: Int) {
        let terminal = statuses.filter { $0.value == .done || $0.value == .error }
        encode(terminal, key: runPrefix + String(projectId))
    }

    static func clearRunStatuses(projectId: Int) {
        UserDefaults.standard.removeObject(forKey: runPrefix + String(projectId))
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encode<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

enum ProjectPlanGraph {
    private static let nodeWidth = 228.0
    private static let nodeHeight = 102.0
    private static let columnGap = 92.0
    private static let rowGap = 36.0

    static func parse(_ text: String) -> ProjectPlanCanvas? {
        guard let candidate = jsonCandidate(text), !candidate.isEmpty else { return nil }
        let sanitized = candidate.replacingOccurrences(
            of: #",\s*([}\]])"#,
            with: "$1",
            options: .regularExpression
        )
        guard let data = sanitized.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        if let goals = payload["goals"] as? [[String: Any]], !goals.isEmpty {
            return parseNested(goals)
        }
        return parseFlat(payload)
    }

    static func layout(
        nodes rawNodes: [(id: String, kind: ProjectPlanNodeKind, title: String, subtitle: String)],
        wires rawWires: [(from: String, to: String)]
    ) -> ProjectPlanCanvas {
        guard !rawNodes.isEmpty else { return .empty }
        let nodeById = Dictionary(uniqueKeysWithValues: rawNodes.map { ($0.id, $0) })
        let nodeIDs = Set(nodeById.keys)
        var seenWires = Set<String>()
        let wires = rawWires.filter {
            let key = "\($0.from)->\($0.to)"
            return $0.from != $0.to && nodeIDs.contains($0.from) && nodeIDs.contains($0.to)
                && seenWires.insert(key).inserted
        }

        var parentByChild: [String: String] = [:]
        var childrenByParent: [String: [String]] = [:]
        for wire in wires {
            guard let parent = nodeById[wire.from], let child = nodeById[wire.to] else { continue }
            let isHierarchy = (parent.kind == .goal && child.kind == .page)
                || (parent.kind == .page && child.kind == .task)
            guard isHierarchy, parentByChild[child.id] == nil else { continue }
            parentByChild[child.id] = parent.id
            childrenByParent[parent.id, default: []].append(child.id)
        }
        for key in childrenByParent.keys {
            childrenByParent[key]?.sort {
                (nodeById[$0]?.title ?? "").localizedCaseInsensitiveCompare(nodeById[$1]?.title ?? "") == .orderedAscending
            }
        }

        var positions: [String: (Double, Double)] = [:]
        var assigned = Set<String>()
        var yCursor = 48.0
        let goals = rawNodes.filter { $0.kind == .goal }
        for goal in goals {
            let pageIDs = childrenByParent[goal.id] ?? []
            let subtreeSlots = max(1, pageIDs.reduce(0) { total, pageID in
                total + max(1, childrenByParent[pageID]?.count ?? 0)
            })
            let subtreeHeight = Double(subtreeSlots) * (nodeHeight + rowGap) - rowGap
            positions[goal.id] = (columnX(.goal), yCursor + max(0, (subtreeHeight - nodeHeight) / 2))
            assigned.insert(goal.id)

            var pageY = yCursor
            for pageID in pageIDs {
                let slots = max(1, childrenByParent[pageID]?.count ?? 0)
                let blockHeight = Double(slots) * (nodeHeight + rowGap) - rowGap
                positions[pageID] = (columnX(.page), pageY + max(0, (blockHeight - nodeHeight) / 2))
                assigned.insert(pageID)
                for (index, taskID) in (childrenByParent[pageID] ?? []).enumerated() {
                    positions[taskID] = (columnX(.task), pageY + Double(index) * (nodeHeight + rowGap))
                    assigned.insert(taskID)
                }
                pageY += Double(slots) * (nodeHeight + rowGap)
            }
            yCursor += Double(subtreeSlots) * (nodeHeight + rowGap) + rowGap
        }

        for kind in ProjectPlanNodeKind.allCases {
            let leftovers = rawNodes
                .filter { $0.kind == kind && !assigned.contains($0.id) }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            for (index, node) in leftovers.enumerated() {
                positions[node.id] = (columnX(kind), yCursor + Double(index) * (nodeHeight + rowGap))
            }
        }

        return ProjectPlanCanvas(
            nodes: rawNodes.map { node in
                let position = positions[node.id] ?? (columnX(node.kind), 48)
                return ProjectPlanNode(
                    id: node.id,
                    kind: node.kind,
                    title: node.title,
                    subtitle: node.subtitle,
                    x: position.0,
                    y: position.1
                )
            },
            wires: wires.enumerated().map {
                ProjectPlanWire(id: "w\($0.offset + 1)", from: $0.element.from, to: $0.element.to)
            }
        )
    }

    private static func parseNested(_ goals: [[String: Any]]) -> ProjectPlanCanvas? {
        var nodes: [(String, ProjectPlanNodeKind, String, String)] = []
        var wires: [(String, String)] = []
        var used = Set<String>()
        var sequence = 1

        func uniqueID(_ preferred: Any?, prefix: String) -> String {
            let raw = text(preferred)
            if !raw.isEmpty, used.insert(raw).inserted { return raw }
            var value = "\(prefix)\(sequence)"
            while !used.insert(value).inserted {
                sequence += 1
                value = "\(prefix)\(sequence)"
            }
            sequence += 1
            return value
        }

        for goal in goals {
            let title = nodeTitle(goal)
            guard !title.isEmpty else { continue }
            let goalID = uniqueID(goal["id"], prefix: "g")
            nodes.append((goalID, .goal, title, nodeSubtitle(goal, fallback: "Area of the product to build.")))
            let pages = (goal["pages"] as? [[String: Any]]) ?? (goal["screens"] as? [[String: Any]]) ?? []
            for page in pages {
                let pageTitle = nodeTitle(page)
                guard !pageTitle.isEmpty else { continue }
                let pageID = uniqueID(page["id"], prefix: "p")
                nodes.append((pageID, .page, pageTitle, nodeSubtitle(page, fallback: "A page in this area of the product.")))
                wires.append((goalID, pageID))
                let tasks = (page["tasks"] as? [[String: Any]]) ?? (page["items"] as? [[String: Any]]) ?? []
                for task in tasks {
                    let taskTitle = nodeTitle(task)
                    guard !taskTitle.isEmpty else { continue }
                    let taskID = uniqueID(task["id"], prefix: "t")
                    nodes.append((taskID, .task, taskTitle, nodeSubtitle(task, fallback: "Implementation work for this page.")))
                    wires.append((pageID, taskID))
                }
            }
        }
        guard !nodes.isEmpty else { return nil }
        return layout(nodes: nodes, wires: wires)
    }

    private static func parseFlat(_ payload: [String: Any]) -> ProjectPlanCanvas? {
        let rows = payload["nodes"] as? [[String: Any]] ?? []
        let nodes = rows.enumerated().compactMap { index, row -> (String, ProjectPlanNodeKind, String, String)? in
            let title = nodeTitle(row)
            guard !title.isEmpty else { return nil }
            let kind = ProjectPlanNodeKind.normalize(text(row["kind"] ?? row["type"])) ?? .task
            return (
                text(row["id"]).isEmpty ? "n\(index + 1)" : text(row["id"]),
                kind,
                title,
                nodeSubtitle(row, fallback: "Details to be defined during implementation.")
            )
        }
        guard !nodes.isEmpty else { return nil }
        let wireRows = (payload["wires"] as? [[String: Any]])
            ?? (payload["edges"] as? [[String: Any]])
            ?? (payload["connections"] as? [[String: Any]])
            ?? []
        let wires = wireRows.compactMap { row -> (String, String)? in
            let from = text(row["from"] ?? row["source"])
            let to = text(row["to"] ?? row["target"])
            return from.isEmpty || to.isEmpty ? nil : (from, to)
        }
        return layout(nodes: nodes, wires: wires)
    }

    private static func jsonCandidate(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: #"```json\s*([\s\S]*?)```"#, options: [.regularExpression, .caseInsensitive]) {
            return fencedBody(String(trimmed[range]))
        }
        if let range = trimmed.range(of: #"```\s*([\s\S]*?)```"#, options: .regularExpression) {
            return fencedBody(String(trimmed[range]))
        }
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start < end else {
            return trimmed.isEmpty ? nil : trimmed
        }
        return String(trimmed[start...end])
    }

    private static func fencedBody(_ value: String) -> String {
        value
            .replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func text(_ value: Any?) -> String {
        if let value = value as? String { return value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let value = value as? NSNumber { return value.stringValue }
        return ""
    }

    private static func nodeTitle(_ row: [String: Any]) -> String {
        text(row["title"] ?? row["label"] ?? row["name"])
    }

    private static func nodeSubtitle(_ row: [String: Any], fallback: String) -> String {
        let value = text(row["subtitle"] ?? row["description"] ?? row["detail"] ?? row["content"])
        return value.isEmpty ? fallback : value
    }

    private static func columnX(_ kind: ProjectPlanNodeKind) -> Double {
        let rank: Double = switch kind {
        case .goal: 0
        case .page: 1
        case .task: 2
        }
        return 72 + rank * (nodeWidth + columnGap)
    }
}

enum ProjectPlanLogic {
    static func workItems(
        canvas: ProjectPlanCanvas,
        rootId: String? = nil
    ) -> [ProjectPlanNode] {
        let byID = Dictionary(uniqueKeysWithValues: canvas.nodes.map { ($0.id, $0) })
        let parents = parentMap(canvas: canvas)
        var children: [String: [String]] = [:]
        for (child, parent) in parents {
            children[parent, default: []].append(child)
        }
        for key in children.keys {
            children[key]?.sort {
                guard let left = byID[$0], let right = byID[$1] else { return false }
                if left.y != right.y { return left.y < right.y }
                return left.title.localizedCaseInsensitiveCompare(right.title) == .orderedAscending
            }
        }

        func flatten(_ id: String) -> [ProjectPlanNode] {
            guard let node = byID[id] else { return [] }
            let childIDs = children[id] ?? []
            if childIDs.isEmpty { return [node] }
            return childIDs.flatMap(flatten)
        }

        if let rootId { return flatten(rootId) }
        let sorted = canvas.nodes.sorted {
            if $0.y != $1.y { return $0.y < $1.y }
            if $0.x != $1.x { return $0.x < $1.x }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        let goals = sorted.filter { $0.kind == .goal && parents[$0.id] == nil }
        let roots = goals.isEmpty ? sorted.filter { parents[$0.id] == nil } : goals
        var seen = Set<String>()
        var result: [ProjectPlanNode] = []
        for node in roots {
            for item in flatten(node.id) where seen.insert(item.id).inserted {
                result.append(item)
            }
        }
        for node in sorted where !seen.contains(node.id) {
            if node.kind == .task || (children[node.id] ?? []).isEmpty {
                seen.insert(node.id)
                result.append(node)
            }
        }
        return result
    }

    static func path(to nodeId: String, canvas: ProjectPlanCanvas) -> [ProjectPlanNode] {
        let byID = Dictionary(uniqueKeysWithValues: canvas.nodes.map { ($0.id, $0) })
        let parents = parentMap(canvas: canvas)
        var result: [ProjectPlanNode] = []
        var current: String? = nodeId
        var seen = Set<String>()
        while let id = current, seen.insert(id).inserted, let node = byID[id] {
            result.insert(node, at: 0)
            current = parents[id]
        }
        return result
    }

    static func derivedStatus(
        nodeId: String,
        canvas: ProjectPlanCanvas,
        statuses: [String: ProjectPlanRunStatus]
    ) -> ProjectPlanRunStatus {
        let items = workItems(canvas: canvas, rootId: nodeId)
        if items.count == 1, items.first?.id == nodeId { return statuses[nodeId] ?? .idle }
        let values = items.map { statuses[$0.id] ?? .idle }
        if values.contains(.running) { return .running }
        if values.contains(.queued) { return .queued }
        if values.contains(.error) { return .error }
        if !values.isEmpty, values.allSatisfy({ $0 == .done }) { return .done }
        return statuses[nodeId] ?? .idle
    }

    private static func parentMap(canvas: ProjectPlanCanvas) -> [String: String] {
        let byID = Dictionary(uniqueKeysWithValues: canvas.nodes.map { ($0.id, $0) })
        var parents: [String: String] = [:]
        for wire in canvas.wires {
            guard let parent = byID[wire.from], let child = byID[wire.to] else { continue }
            let preferred = child.kind == .page
                ? parent.kind == .goal
                : child.kind == .task && (parent.kind == .page || parent.kind == .goal)
            guard preferred else { continue }
            if let currentID = parents[child.id], let current = byID[currentID] {
                let rank: [ProjectPlanNodeKind: Int] = [.goal: 0, .page: 1, .task: 2]
                if rank[parent.kind, default: 2] >= rank[current.kind, default: 2] { continue }
            }
            parents[child.id] = parent.id
        }
        return parents
    }
}

enum ProjectPlanPrompts {
    static func generation(idea: String, rootPath: String) -> String {
        """
        IMPORTANT: This is a planning-only task.

        You MUST write output files under the hidden folder `.webuildfy/plan/` at \(rootPath).
        Do NOT modify, create, or delete any other project files.
        Do NOT run shell commands unless required to create the folder and files below.

        You are planning how we will build this application. The plan has exactly three levels:
        1. Goals — areas of the product we will work on.
        2. Pages — actual pages a user opens in that area.
        3. Tasks — concrete implementation work for that page.

        Project idea:
        <project_idea>
        \(idea.trimmingCharacters(in: .whitespacesAndNewlines))
        </project_idea>

        Write exactly these two files:
        1. `.webuildfy/plan/plan-prd.md`
           Markdown with a project overview, `## Goal:`, `### Page:`, and `- Task:` entries.
        2. `.webuildfy/plan/plan-graph.json`
           Valid JSON only using this exact shape:
           {"goals":[{"id":"g1","title":"Public website","subtitle":"Customer-facing site","pages":[{"id":"p1","title":"Home","subtitle":"Landing page","tasks":[{"id":"t1","title":"Build hero section","subtitle":"Headline, copy, CTA, and media"}]}]}]}

        Rules:
        - Use only Goals → Pages → Tasks.
        - Create 2-5 real work-area goals.
        - Put the actual user-opened pages under each goal.
        - Add 3-8 specific, buildable tasks under every page.
        - Include authentication, settings, and admin pages when needed.
        - Use unique g, p, and t ids.
        - Keep both files exactly in sync.

        When finished, reply briefly confirming both files were written. Do not paste the JSON in chat.
        """
    }

    static func implementation(
        node: ProjectPlanNode,
        path: [ProjectPlanNode],
        current: Int,
        total: Int
    ) -> String {
        let pathLines = path.map {
            let detail = $0.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return "- \($0.kind.label): \($0.title)\(detail.isEmpty ? "" : " — \(detail)")"
        }.joined(separator: "\n")
        let progress = total > 1 ? "\nThis is item \(current) of \(total) in the current plan run.\n" : ""
        return """
        Implement this item from the project plan. Do not start other plan items.

        Plan path:
        \(pathLines)

        Current item: \(node.kind.label) "\(node.title)"
        Details: \(node.subtitle.isEmpty ? "No extra details were provided for this item." : node.subtitle)
        \(progress)
        Implement only this item in the existing project. Follow the current architecture, styling, and conventions. Keep the change focused on this path.
        """
    }
}

import XCTest
@testable import WebuildfyMac

final class ProjectPlanTests: XCTestCase {
    func testZoomKeepsTheCanvasPointUnderTheMouseFixed() {
        let original = ProjectPlanCanvasGeometry(viewport: CGSize(width: -230, height: 147), scale: 0.92)
        for anchor in [CGPoint.zero, CGPoint(x: 420, y: 280), CGPoint(x: 1050, y: 650)] {
            let worldX = (anchor.x - original.viewport.width) / original.scale
            let worldY = (anchor.y - original.viewport.height) / original.scale
            var geometry = original
            for requestedScale in [1.2, 1.7, 2.5, 0.8, 0.45, 0.1, 0.92] {
                geometry = geometry.zoomed(to: requestedScale, around: anchor)
                XCTAssertEqual(geometry.viewport.width + worldX * geometry.scale, anchor.x, accuracy: 0.001)
                XCTAssertEqual(geometry.viewport.height + worldY * geometry.scale, anchor.y, accuracy: 0.001)
                XCTAssertEqual(geometry.scale, min(1.7, max(0.45, requestedScale)))
            }
            XCTAssertEqual(geometry.viewport.width, original.viewport.width, accuracy: 0.001)
            XCTAssertEqual(geometry.viewport.height, original.viewport.height, accuracy: 0.001)
        }
    }

    func testDragTracksPointerAndPortsAtEveryZoomLevel() {
        let node = ProjectPlanNode(id: "g", kind: .goal, title: "Goal", subtitle: "", x: 120, y: 80)
        let translation = CGSize(width: 137, height: -59)
        for scale in [0.45, 0.92, 1.0, 1.7] {
            let geometry = ProjectPlanCanvasGeometry(viewport: CGSize(width: -230, height: 147), scale: scale)
            let origin = geometry.movedOrigin(of: node, translation: translation)
            var moved = node
            moved.x = origin.x
            moved.y = origin.y
            XCTAssertEqual(geometry.center(of: moved).x - geometry.center(of: node).x, translation.width, accuracy: 0.001)
            XCTAssertEqual(geometry.center(of: moved).y - geometry.center(of: node).y, translation.height, accuracy: 0.001)
            XCTAssertEqual(geometry.input(of: moved).x, geometry.center(of: moved).x - 114 * scale, accuracy: 0.001)
            XCTAssertEqual(geometry.output(of: moved).x, geometry.center(of: moved).x + 114 * scale, accuracy: 0.001)
            XCTAssertEqual(geometry.output(of: moved).y, geometry.center(of: moved).y, accuracy: 0.001)
        }
    }

    func testWireDropAcceptsInputOrCardAndRejectsSourceAndEmptySpace() {
        let source = ProjectPlanNode(id: "g", kind: .goal, title: "Goal", subtitle: "", x: 20, y: 40)
        let target = ProjectPlanNode(id: "p", kind: .page, title: "Page", subtitle: "", x: 500, y: 240)
        for scale in [0.45, 0.92, 1.7] {
            let geometry = ProjectPlanCanvasGeometry(viewport: CGSize(width: 70, height: -20), scale: scale)
            let nodes = [source, target]
            let input = geometry.input(of: target)
            XCTAssertEqual(geometry.connectionTarget(at: input, excluding: source.id, nodes: nodes), target.id)
            XCTAssertEqual(geometry.connectionTarget(at: CGPoint(x: input.x - 17, y: input.y), excluding: source.id, nodes: nodes), target.id)
            XCTAssertEqual(geometry.connectionTarget(at: geometry.center(of: target), excluding: source.id, nodes: nodes), target.id)
            XCTAssertNil(geometry.connectionTarget(at: geometry.center(of: source), excluding: source.id, nodes: nodes))
            XCTAssertNil(geometry.connectionTarget(at: CGPoint(x: -1000, y: -1000), excluding: source.id, nodes: nodes))
        }
    }

    func testNestedPlanParsesAndBuildsHierarchy() throws {
        let json = """
        {
          "goals": [{
            "id": "g1",
            "title": "Public website",
            "subtitle": "Customer-facing pages",
            "pages": [{
              "id": "p1",
              "title": "Home",
              "tasks": [
                {"id": "t1", "title": "Build hero"},
                {"id": "t2", "title": "Add testimonials"}
              ]
            }]
          }]
        }
        """

        let canvas = try XCTUnwrap(ProjectPlanGraph.parse(json))
        XCTAssertEqual(canvas.nodes.count, 4)
        XCTAssertEqual(canvas.wires.count, 3)
        XCTAssertEqual(ProjectPlanLogic.path(to: "t1", canvas: canvas).map(\.id), ["g1", "p1", "t1"])
        XCTAssertEqual(ProjectPlanLogic.workItems(canvas: canvas).map(\.id), ["t2", "t1"])
    }

    func testFlatLegacyKindsAndTrailingCommasAreAccepted() throws {
        let json = """
        ```json
        {
          "nodes": [
            {"id": "g", "type": "objective", "title": "Admin"},
            {"id": "p", "type": "screen", "title": "Users"},
            {"id": "t", "type": "decision", "title": "Load users"},
          ],
          "edges": [
            {"source": "g", "target": "p"},
            {"source": "p", "target": "t"},
          ],
        }
        ```
        """

        let canvas = try XCTUnwrap(ProjectPlanGraph.parse(json))
        XCTAssertEqual(canvas.nodes.map(\.kind), [.goal, .page, .task])
        XCTAssertEqual(ProjectPlanLogic.workItems(canvas: canvas).map(\.id), ["t"])
    }

    func testParentStatusIsDerivedFromLeafItems() {
        let canvas = ProjectPlanGraph.layout(
            nodes: [
                ("g", .goal, "Goal", "Goal details"),
                ("p", .page, "Page", "Page details"),
                ("t1", .task, "First", "First details"),
                ("t2", .task, "Second", "Second details"),
            ],
            wires: [("g", "p"), ("p", "t1"), ("p", "t2")]
        )

        XCTAssertEqual(
            ProjectPlanLogic.derivedStatus(
                nodeId: "g",
                canvas: canvas,
                statuses: ["t1": .done, "t2": .running]
            ),
            .running
        )
        XCTAssertEqual(
            ProjectPlanLogic.derivedStatus(
                nodeId: "p",
                canvas: canvas,
                statuses: ["t1": .done, "t2": .done]
            ),
            .done
        )
    }
}

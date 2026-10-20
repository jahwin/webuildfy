import XCTest
@testable import WebuildfyMac

final class PreviewDownloadAttachmentTests: XCTestCase {
    func testReservedNamesDoNotCollideBeforeTheFileExists() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy-download-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = WorkspacePreviewDownloadDestination.uniqueFileURL(
            inDirectory: directory.path,
            filename: "shot.png"
        )
        let second = WorkspacePreviewDownloadDestination.uniqueFileURL(
            inDirectory: directory.path,
            filename: "shot.png",
            reservedPaths: [first.path]
        )

        XCTAssertEqual(first.lastPathComponent, "shot.png")
        XCTAssertEqual(second.lastPathComponent, "shot (1).png")
        XCTAssertNotEqual(first.path, second.path)
    }

    func testRasterImagesAreRecognizedFromFileBytes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy-download-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let png = directory.appendingPathComponent("pixel.png")
        let bytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        try bytes.write(to: png)
        XCTAssertTrue(WorkspacePreviewCapture.isRasterImageFile(png))
        XCTAssertNotNil(WorkspacePreviewCapture.thumbnailJPEG(fromFile: png))

        let note = directory.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: note)
        XCTAssertFalse(WorkspacePreviewCapture.isRasterImageFile(note))
        XCTAssertNil(WorkspacePreviewCapture.thumbnailJPEG(fromFile: note))
    }

    func testRasterAttachmentsAreRewrittenAsJPEG() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy-download-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let png = directory.appendingPathComponent("pixel.png")
        let bytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        try bytes.write(to: png)

        let jpeg = WorkspacePreviewCapture.compressedAttachment(fromFile: png, projectId: 42)
        XCTAssertEqual(jpeg?.pathExtension.lowercased(), "jpg")
        XCTAssertNotNil(jpeg)
        XCTAssertTrue(WorkspacePreviewCapture.isRasterImageFile(jpeg!))
    }
}

import Foundation
import AppKit
import PDFKit
import AVFoundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1)
}
func imagePayload(_ image: NSImage) throws -> [String: Any] {
    guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
          let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
        throw NSError(domain: "Webuildfy", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot render attachment preview."])
    }
    return ["data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"]
}
func process(_ url: URL, mime: String) async throws -> [String: Any] {
    if mime == "application/pdf" {
        guard let document = PDFDocument(url: url), !document.isLocked else { fail("The PDF is invalid or password protected.") }
        guard document.pageCount > 0, document.pageCount <= 20 else { fail("Attach a PDF with 1–20 pages.") }
        var text: [String] = [], images: [[String: Any]] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            text.append("Page \(index + 1):\n\(page.string ?? "[Scanned page: see the attached page image]")")
            let bounds = page.bounds(for: .cropBox)
            let scale = 1200 / max(bounds.width, bounds.height, 1)
            images.append(try imagePayload(page.thumbnail(of: NSSize(width: bounds.width * scale, height: bounds.height * scale), for: .cropBox)))
        }
        return ["text": text.joined(separator: "\n\n"), "images": images]
    }
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration).seconds
    guard duration.isFinite, duration > 0, duration <= 600 else { fail("Attach a video up to 10 minutes long.") }
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 1200, height: 1200)
    let count = min(12, max(1, Int(ceil(duration))))
    var images: [[String: Any]] = [], stamps: [String] = []
    for index in 0..<count {
        let seconds = duration * Double(index) / Double(count)
        let (frame, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        images.append(try imagePayload(NSImage(cgImage: frame, size: .zero)))
        stamps.append(String(format: "Frame %d: %.2f seconds", index + 1, seconds))
    }
    var result: [String: Any] = ["text": "Video duration: \(duration) seconds. These are sampled video frames in order, not the complete frame sequence.\n" + stamps.joined(separator: "\n"), "images": images]
    if !(try await asset.loadTracks(withMediaType: .audio)).isEmpty {
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { fail("Cannot extract this video's audio.") }
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("webuildfy-audio-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        if #available(macOS 15, *) {
            try await export.export(to: audio, as: .m4a)
        } else {
            export.outputURL = audio; export.outputFileType = .m4a
            await export.export()
            guard export.status == .completed else { throw export.error ?? NSError(domain: "Webuildfy", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot extract video audio."]) }
        }
        let bytes = try Data(contentsOf: audio)
        guard bytes.count <= 40 * 1024 * 1024 else { fail("The video's audio exceeds 40 MiB.") }
        result["audio"] = ["data": bytes.base64EncodedString(), "mimeType": "audio/mp4"]
    }
    return result
}
guard CommandLine.arguments.count == 3 else { fail("A media file and MIME type are required.") }
Task {
    do {
        let result = try await process(URL(fileURLWithPath: CommandLine.arguments[1]), mime: CommandLine.arguments[2])
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result)); exit(0)
    } catch { fail(error.localizedDescription) }
}
RunLoop.main.run()

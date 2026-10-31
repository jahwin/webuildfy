import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

enum WorkspacePreviewCaptureError: LocalizedError {
    case noPreview
    case regionTooSmall
    case snapshotFailed
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .noPreview:
            "There is no preview page to capture."
        case .regionTooSmall:
            "Select a larger region of the preview."
        case .snapshotFailed:
            "Could not capture the preview."
        case .encodeFailed:
            "Could not save the preview capture."
        }
    }
}

enum WorkspacePreviewCapture {
    /// Keep screenshots sharp, but stop a full retina window from becoming a multi-megabyte image.
    static let maxPixelWidth: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.72
    static let minPoints: CGFloat = 8

    static func jpegData(from image: NSImage, quality: CGFloat = jpegQuality, maxPixelSize: CGFloat = maxPixelWidth) -> Data? {
        guard let cgImage = scaledCGImage(from: image, maxPixelWidth: maxPixelSize) else {
            return nil
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(
            destination,
            cgImage,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    static func compressedAttachment(fromFile url: URL, projectId: Int) -> URL? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelWidth,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        guard let jpeg = jpegData(from: image) else { return nil }
        return try? writeJPEG(jpeg, projectId: projectId)
    }

    private static func scaledCGImage(from image: NSImage, maxPixelWidth: CGFloat) -> CGImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        guard width > 1, height > 1 else { return cgImage }
        let scale = min(1, maxPixelWidth / max(width, height))
        if scale >= 0.99 { return cgImage }
        let target = CGSize(width: floor(width * scale), height: floor(height * scale))
        guard let context = CGContext(
            data: nil,
            width: Int(target.width),
            height: Int(target.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return cgImage }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(origin: .zero, size: target))
        return context.makeImage() ?? cgImage
    }

    static func thumbnailJPEG(from image: NSImage, maxPixelWidth: CGFloat = 96) -> Data? {
        let source = image.size
        guard source.width > 1, source.height > 1 else { return nil }
        let scale = min(1, maxPixelWidth / source.width)
        let target = NSSize(width: max(1, floor(source.width * scale)), height: max(1, floor(source.height * scale)))
        let thumb = NSImage(size: target)
        thumb.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(
            in: NSRect(origin: .zero, size: target),
            from: NSRect(origin: .zero, size: source),
            operation: .copy,
            fraction: 1
        )
        thumb.unlockFocus()
        return jpegData(from: thumb, quality: 0.6)
    }

    static func attachmentDirectory(projectId: Int) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("webuildfy", isDirectory: true)
            .appendingPathComponent("pending-attachments", isDirectory: true)
            .appendingPathComponent(String(projectId), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func writeJPEG(_ data: Data, projectId: Int) throws -> URL {
        let directory = try attachmentDirectory(projectId: projectId)
        let url = directory.appendingPathComponent("preview-\(UUID().uuidString.lowercased()).jpg")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// True when the file bytes are a picture the coding agent can open, same as a preview capture.
    static func isRasterImageFile(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let typeId = CGImageSourceGetType(source) as String?,
              let type = UTType(typeId)
        else { return false }
        guard type.conforms(to: .image) else { return false }
        if type.conforms(to: .pdf) { return false }
        if type.identifier == UTType.svg.identifier { return false }
        return true
    }

    static func thumbnailJPEG(fromFile url: URL, maxPixelWidth: CGFloat = 96) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelWidth,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        return jpegData(from: image, quality: 0.6)
    }

    static func deleteFile(_ path: String) {
        guard path.contains("/webuildfy/pending-attachments/") else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Burn drawings and text into the capture so the file the agent opens matches the editor.
    static func flattenedJPEG(base: NSImage, markup: WorkspaceCaptureMarkup) -> Data? {
        guard let cgImage = base.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 1, height > 1,
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        let canvas = CGSize(width: CGFloat(width), height: CGFloat(height))
        context.draw(cgImage, in: CGRect(origin: .zero, size: canvas))
        for stroke in markup.strokes {
            draw(stroke, in: context, canvas: canvas)
        }
        for label in markup.labels where !label.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draw(label, in: context, canvas: canvas)
        }
        guard let rendered = context.makeImage() else { return nil }
        let image = NSImage(cgImage: rendered, size: NSSize(width: width, height: height))
        return jpegData(from: image, quality: 0.82)
    }

    private static func draw(_ stroke: WorkspaceCaptureStroke, in context: CGContext, canvas: CGSize) {
        let color = WorkspaceMarkupInk.nsColor(stroke.colorHex)
        let lineWidth = max(2, canvas.width * 0.005)
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let points = stroke.points.map { point in
            CGPoint(x: point.x * canvas.width, y: (1 - point.y) * canvas.height)
        }
        guard let first = points.first else { return }
        if points.count == 1 {
            context.fillEllipse(in: CGRect(
                x: first.x - lineWidth / 2,
                y: first.y - lineWidth / 2,
                width: lineWidth,
                height: lineWidth
            ))
            return
        }
        context.beginPath()
        context.move(to: first)
        for point in points.dropFirst() {
            context.addLine(to: point)
        }
        context.strokePath()
    }

    private static func draw(_ label: WorkspaceCaptureLabel, in context: CGContext, canvas: CGSize) {
        let text = label.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let fontSize = canvas.width * 0.032
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let ink = WorkspaceMarkupInk.nsColor(label.colorHex)
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let textHeight = ascent + descent
        let padX = canvas.width * 0.012
        let padY = canvas.width * 0.006
        let pill = CGSize(width: textWidth + padX * 2, height: textHeight + padY * 2)
        let center = CGPoint(x: label.x * canvas.width, y: (1 - label.y) * canvas.height)
        let pillRect = CGRect(
            x: center.x - pill.width / 2,
            y: center.y - pill.height / 2,
            width: pill.width,
            height: pill.height
        )
        let radius = canvas.width * 0.008
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(pillPath)
        context.setFillColor(WorkspaceMarkupInk.pillColor(for: label.colorHex).cgColor)
        context.fillPath()
        context.addPath(pillPath)
        context.setStrokeColor(ink.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(max(1, canvas.width * 0.002))
        context.strokePath()
        context.textPosition = CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY + descent)
        CTLineDraw(line, context)
    }
}

enum WorkspaceMarkupInk {
    static let palette = ["#F87171", "#FACC15", "#FFFFFF", "#111827", "#A78BFA"]

    static func nsColor(_ hex: String) -> NSColor {
        let rgb = rgbComponents(hex)
        return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
    }

    static func isDark(_ hex: String) -> Bool {
        let rgb = rgbComponents(hex)
        return (0.299 * rgb.r) + (0.587 * rgb.g) + (0.114 * rgb.b) < 0.45
    }

    static func pillColor(for hex: String) -> NSColor {
        isDark(hex)
            ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92)
            : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.72)
    }

    private static func rgbComponents(_ hex: String) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        var rgb: UInt64 = 0
        Scanner(string: value).scanHexInt64(&rgb)
        return (
            CGFloat((rgb >> 16) & 0xFF) / 255,
            CGFloat((rgb >> 8) & 0xFF) / 255,
            CGFloat(rgb & 0xFF) / 255
        )
    }
}

/// Sits above the preview web view and records a drag. Mouse events stay in AppKit so the web view cannot steal them.
final class WorkspacePreviewCropNSView: NSView {
    var onComplete: ((CGRect, CGSize) -> Void)?
    var onCancel: (() -> Void)?

    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var keyMonitor: Any?

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeKeyMonitor()
        } else {
            installKeyMonitor()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        let point = clamped(convert(event.locationInWindow, from: nil))
        dragStart = point
        dragCurrent = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragCurrent = clamped(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {}

    override func magnify(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard let dragStart else { return }
        let end = clamped(convert(event.locationInWindow, from: nil))
        let rect = normalizedRect(from: dragStart, to: end)
        let size = bounds.size
        self.dragStart = nil
        dragCurrent = nil
        needsDisplay = true
        guard rect.width >= WorkspacePreviewCapture.minPoints, rect.height >= WorkspacePreviewCapture.minPoints else {
            return
        }
        onComplete?(rect, size)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.18).setFill()
        bounds.fill()

        if let rect = selectionRect {
            let shade = NSBezierPath(rect: bounds)
            shade.append(NSBezierPath(rect: rect))
            shade.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.35).setFill()
            shade.fill()

            NSColor(calibratedRed: 124 / 255, green: 58 / 255, blue: 237 / 255, alpha: 0.12).setFill()
            rect.fill()

            let border = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
            border.lineWidth = 2
            border.setLineDash([6, 4], count: 2, phase: 0)
            NSColor(calibratedRed: 167 / 255, green: 139 / 255, blue: 250 / 255, alpha: 0.95).setStroke()
            border.stroke()
        }

        drawHint()
    }

    private var selectionRect: CGRect? {
        guard let dragStart, let dragCurrent else { return nil }
        let rect = normalizedRect(from: dragStart, to: dragCurrent)
        guard rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }

    private func drawHint() {
        let title = dragStart == nil ? "Drag to select a region  ·  Esc to cancel" : "Release to capture"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.92),
        ]
        let textSize = (title as NSString).size(withAttributes: attributes)
        let pill = NSRect(
            x: max(8, (bounds.width - textSize.width - 20) / 2),
            y: 10,
            width: textSize.width + 20,
            height: textSize.height + 8
        )
        NSColor(calibratedWhite: 0.08, alpha: 0.86).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        let stroke = NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2)
        stroke.lineWidth = 1
        stroke.stroke()
        (title as NSString).draw(
            at: NSPoint(x: pill.minX + 10, y: pill.minY + 4),
            withAttributes: attributes
        )
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), bounds.width),
            y: min(max(point.y, 0), bounds.height)
        )
    }

    private func normalizedRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 else { return event }
            self.onCancel?()
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }
}

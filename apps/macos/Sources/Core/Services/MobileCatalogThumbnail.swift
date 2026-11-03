import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MobileCatalogThumbnail {
    private static let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    static func data(at path: String?, isCover: Bool) -> Data? {
        guard let path,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }

        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let size = attributes[.size] as? Int ?? 0
        let key = "\(isCover):\(modified):\(size):\(path)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached.length > 0 ? cached as Data : nil
        }

        let data = makeThumbnail(at: URL(fileURLWithPath: path), isCover: isCover)
        let cached = (data ?? Data()) as NSData
        cache.setObject(cached, forKey: key, cost: max(cached.length, 1))
        return data
    }

    private static func makeThumbnail(at url: URL, isCover: Bool) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let sizes = isCover ? [384, 256, 160] : [120, 80, 48]
        for size in sizes {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            let hasAlpha = [.first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly]
                .contains(thumbnail.alphaInfo)
            let useJPEG = isCover && !hasAlpha
            let type = useJPEG ? UTType.jpeg : UTType.png
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
                return nil
            }
            let properties = [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary
            CGImageDestinationAddImage(destination, thumbnail, useJPEG ? properties : nil)
            if CGImageDestinationFinalize(destination), data.length <= 24 * 1024 {
                return data as Data
            }
        }
        return nil
    }
}

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImportedImageMetadata: Sendable {
    let width: Int
    let height: Int
    let capturedAt: Date?
}

enum ImageProcessor {
    static func process(
        sourceURL: URL,
        originalName: String,
        storageName: String,
        thumbnailURL: URL
    ) throws -> ImportedImageMetadata {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw PhotoLibraryError.unreadableImage(originalName)
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? image.width
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? image.height
        let capturedAt = captureDate(from: properties)

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            thumbnailOptions as CFDictionary
        ) else {
            throw PhotoLibraryError.thumbnailCreationFailed(originalName)
        }

        guard let destination = CGImageDestinationCreateWithURL(
            thumbnailURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw PhotoLibraryError.thumbnailCreationFailed(originalName)
        }
        let thumbnailProperties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.82
        ]
        CGImageDestinationAddImage(destination, thumbnail, thumbnailProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw PhotoLibraryError.thumbnailCreationFailed(originalName)
        }

        return ImportedImageMetadata(width: width, height: height, capturedAt: capturedAt)
    }

    static func fileExtension(for sourceURL: URL) -> String {
        let ext = sourceURL.pathExtension.lowercased()
        let allowed = CharacterSet.alphanumerics
        return ext.unicodeScalars.allSatisfy { allowed.contains($0) } && !ext.isEmpty ? ext : "img"
    }

    private static func captureDate(from properties: [CFString: Any]?) -> Date? {
        guard
            let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any],
            let dateString = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: dateString)
    }
}

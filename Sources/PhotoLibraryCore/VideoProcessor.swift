import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImportedVideoMetadata: Sendable {
    let width: Int
    let height: Int
    let duration: Double
    let capturedAt: Date?
}

enum VideoProcessor {
    static func process(
        sourceURL: URL,
        originalName: String,
        thumbnailURL: URL?
    ) async throws -> ImportedVideoMetadata {
        let asset = AVURLAsset(url: sourceURL)

        let durationTime: CMTime
        let tracks: [AVAssetTrack]
        do {
            durationTime = try await asset.load(.duration)
            tracks = try await asset.loadTracks(withMediaType: .video)
        } catch {
            throw PhotoLibraryError.unreadableVideo(originalName)
        }

        let seconds = CMTimeGetSeconds(durationTime)
        guard seconds.isFinite, seconds > 0, let track = tracks.first else {
            throw PhotoLibraryError.unreadableVideo(originalName)
        }

        let dimensions: (width: Int, height: Int)
        do {
            let naturalSize = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let oriented = naturalSize.applying(transform)
            dimensions = (
                Int(abs(oriented.width).rounded()),
                Int(abs(oriented.height).rounded())
            )
        } catch {
            throw PhotoLibraryError.unreadableVideo(originalName)
        }

        if let thumbnailURL {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 640)
            let requestedSeconds = min(max(seconds * 0.1, 0), max(0, seconds - 0.05))
            let requestedTime = CMTime(seconds: requestedSeconds, preferredTimescale: 600)
            let image: CGImage
            do {
                image = try await generator.image(at: requestedTime).image
            } catch {
                throw PhotoLibraryError.thumbnailCreationFailed(originalName)
            }
            try writeJPEG(image, to: thumbnailURL, originalName: originalName)
        }

        let creationDate = try? sourceURL
            .resourceValues(forKeys: [.creationDateKey])
            .creationDate
        return ImportedVideoMetadata(
            width: dimensions.width,
            height: dimensions.height,
            duration: seconds,
            capturedAt: creationDate
        )
    }

    private static func writeJPEG(
        _ image: CGImage,
        to url: URL,
        originalName: String
    ) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw PhotoLibraryError.thumbnailCreationFailed(originalName)
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw PhotoLibraryError.thumbnailCreationFailed(originalName)
        }
    }
}

import Foundation

public struct PhotoLibraryPaths: Sendable {
    public let rootURL: URL
    public let databaseURL: URL
    public let originalsURL: URL
    public let thumbnailsURL: URL
    public let stagingURL: URL

    public init(rootURL: URL = PhotoLibraryPaths.defaultRootURL) {
        self.rootURL = rootURL.standardizedFileURL
        self.databaseURL = self.rootURL.appendingPathComponent("library.sqlite")
        self.originalsURL = self.rootURL.appendingPathComponent("originals", isDirectory: true)
        self.thumbnailsURL = self.rootURL.appendingPathComponent("thumbnails", isDirectory: true)
        self.stagingURL = self.rootURL.appendingPathComponent(".staging", isDirectory: true)
    }

    public static var defaultRootURL: URL {
        if let override = ProcessInfo.processInfo.environment["PHOTO_LIBRARY_ROOT"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
        return pictures.appendingPathComponent("照片库", isDirectory: true)
    }

    public func prepare() throws {
        let fileManager = FileManager.default
        do {
            for directory in [rootURL, originalsURL, thumbnailsURL, stagingURL] {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            }
        } catch {
            throw PhotoLibraryError.storageFailure("无法准备本地照片库目录。")
        }
    }

    public func cleanStaging() throws {
        let fileManager = FileManager.default
        do {
            if fileManager.fileExists(atPath: stagingURL.path) {
                let children = try fileManager.contentsOfDirectory(
                    at: stagingURL,
                    includingPropertiesForKeys: nil
                )
                for child in children {
                    try fileManager.removeItem(at: child)
                }
            }
        } catch {
            throw PhotoLibraryError.storageFailure("无法清理导出暂存目录。")
        }
    }
}

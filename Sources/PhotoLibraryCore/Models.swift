import Foundation

public enum MediaKind: String, Codable, Sendable {
    case photo
    case video
    case livePhoto
}

public struct PhotoFolder: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var parentID: UUID?
    public var name: String
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        parentID: UUID? = nil,
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct Photo: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var folderID: UUID?
    public let originalName: String
    public let storageName: String
    public let thumbnailName: String
    public var story: String
    public let importedAt: Date
    public let capturedAt: Date?
    public let width: Int
    public let height: Int
    public let fileSize: Int64
    public let mediaKind: MediaKind
    public let motionStorageName: String?
    public let motionOriginalName: String?
    public let duration: Double?
    public let sourceIdentifier: String?
    public let contentHash: String?
    public let trashedAt: Date?

    public var isTrashed: Bool { trashedAt != nil }

    public init(
        id: UUID = UUID(),
        folderID: UUID? = nil,
        originalName: String,
        storageName: String,
        thumbnailName: String,
        story: String = "",
        importedAt: Date = Date(),
        capturedAt: Date? = nil,
        width: Int,
        height: Int,
        fileSize: Int64,
        mediaKind: MediaKind = .photo,
        motionStorageName: String? = nil,
        motionOriginalName: String? = nil,
        duration: Double? = nil,
        sourceIdentifier: String? = nil,
        contentHash: String? = nil,
        trashedAt: Date? = nil
    ) {
        self.id = id
        self.folderID = folderID
        self.originalName = originalName
        self.storageName = storageName
        self.thumbnailName = thumbnailName
        self.story = story
        self.importedAt = importedAt
        self.capturedAt = capturedAt
        self.width = width
        self.height = height
        self.fileSize = fileSize
        self.mediaKind = mediaKind
        self.motionStorageName = motionStorageName
        self.motionOriginalName = motionOriginalName
        self.duration = duration
        self.sourceIdentifier = sourceIdentifier
        self.contentHash = contentHash
        self.trashedAt = trashedAt
    }
}

public struct LibrarySnapshot: Sendable {
    public var photos: [Photo]
    public var folders: [PhotoFolder]

    public init(photos: [Photo] = [], folders: [PhotoFolder] = []) {
        self.photos = photos
        self.folders = folders
    }

    public static let empty = LibrarySnapshot()

    public func children(of parentID: UUID?) -> [PhotoFolder] {
        folders
            .filter { $0.parentID == parentID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func folderPathComponents(for folderID: UUID?) -> [String] {
        guard let folderID else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        var components: [String] = []
        var seen = Set<UUID>()
        var currentID: UUID? = folderID

        while let id = currentID, let folder = byID[id], seen.insert(id).inserted {
            components.append(folder.name)
            currentID = folder.parentID
        }

        return components.reversed()
    }

    public func folderPath(for folderID: UUID?) -> String? {
        let components = folderPathComponents(for: folderID)
        return components.isEmpty ? nil : components.joined(separator: " / ")
    }

    public func descendantFolderIDs(of folderID: UUID) -> Set<UUID> {
        var result = Set<UUID>()
        var pending = [folderID]

        while let current = pending.popLast() {
            for child in folders where child.parentID == current {
                if result.insert(child.id).inserted {
                    pending.append(child.id)
                }
            }
        }

        return result
    }
}

public struct ImportFailure: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let fileName: String
    public let message: String

    public init(id: UUID = UUID(), fileName: String, message: String) {
        self.id = id
        self.fileName = fileName
        self.message = message
    }
}

public struct ImportResult: Sendable {
    public let imported: [Photo]
    public let failures: [ImportFailure]
    public let skippedCount: Int
    public let limitedPhotoAccess: Bool

    public init(
        imported: [Photo],
        failures: [ImportFailure],
        skippedCount: Int = 0,
        limitedPhotoAccess: Bool = false
    ) {
        self.imported = imported
        self.failures = failures
        self.skippedCount = skippedCount
        self.limitedPhotoAccess = limitedPhotoAccess
    }
}

public struct ImportProgress: Sendable {
    public let completed: Int
    public let total: Int
    public let currentFileName: String

    public init(completed: Int, total: Int, currentFileName: String) {
        self.completed = completed
        self.total = total
        self.currentFileName = currentFileName
    }
}

public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    public let contentHash: String
    public let photoIDs: [UUID]

    public var id: String { contentHash }

    public init(contentHash: String, photoIDs: [UUID]) {
        self.contentHash = contentHash
        self.photoIDs = photoIDs
    }
}

public struct DuplicateScanResult: Sendable {
    public let groups: [DuplicateGroup]
    public let checkedPhotoCount: Int
    public let backfilledHashCount: Int
    public let unreadablePhotoCount: Int
    public let completedAt: Date

    public var duplicatePhotoIDs: Set<UUID> {
        Set(groups.flatMap(\.photoIDs))
    }

    public var duplicatePhotoCount: Int {
        duplicatePhotoIDs.count
    }

    public init(
        groups: [DuplicateGroup],
        checkedPhotoCount: Int,
        backfilledHashCount: Int,
        unreadablePhotoCount: Int,
        completedAt: Date = Date()
    ) {
        self.groups = groups
        self.checkedPhotoCount = checkedPhotoCount
        self.backfilledHashCount = backfilledHashCount
        self.unreadablePhotoCount = unreadablePhotoCount
        self.completedAt = completedAt
    }
}

public struct FolderDeletionResult: Sendable {
    public let removedFolderCount: Int
    public let unclassifiedPhotoCount: Int
    public let trashedPhotoCount: Int

    public init(
        removedFolderCount: Int,
        unclassifiedPhotoCount: Int,
        trashedPhotoCount: Int = 0
    ) {
        self.removedFolderCount = removedFolderCount
        self.unclassifiedPhotoCount = unclassifiedPhotoCount
        self.trashedPhotoCount = trashedPhotoCount
    }
}

public enum ExportMode: String, Sendable, CaseIterable {
    case all
    case categories
}

public struct ExportResult: Sendable {
    public let archiveURL: URL
    public let photoCount: Int
    public let folderCount: Int

    public init(archiveURL: URL, photoCount: Int, folderCount: Int) {
        self.archiveURL = archiveURL
        self.photoCount = photoCount
        self.folderCount = folderCount
    }
}

public enum PhotoLibraryError: LocalizedError, Sendable {
    case invalidFolderName
    case duplicateFolderName
    case folderNotFound
    case unreadableImage(String)
    case unreadableVideo(String)
    case thumbnailCreationFailed(String)
    case storageFailure(String)
    case databaseFailure(String)
    case noFolders
    case emptyLibrary
    case exportFailed(String)
    case photoLibraryAccessDenied
    case photoLibraryResourceUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFolderName:
            return "文件夹名称不能为空，且不能包含“/”“:”或“\\”。"
        case .duplicateFolderName:
            return "同一级目录中已经存在同名文件夹。"
        case .folderNotFound:
            return "所选文件夹已不存在。"
        case .unreadableImage(let name):
            return "无法读取照片“\(name)”。文件可能已损坏或格式不受支持。"
        case .unreadableVideo(let name):
            return "无法读取视频“\(name)”。文件可能已损坏或格式不受支持。"
        case .thumbnailCreationFailed(let name):
            return "无法为“\(name)”生成缩略图。"
        case .storageFailure(let message), .databaseFailure(let message), .exportFailed(let message):
            return message
        case .noFolders:
            return "还没有分类文件夹，请先建立分类。"
        case .emptyLibrary:
            return "照片库里还没有照片。"
        case .photoLibraryAccessDenied:
            return "没有 Apple 照片图库访问权限。请在“系统设置 → 隐私与安全性 → 照片”中允许访问后重试。"
        case .photoLibraryResourceUnavailable(let name):
            return "无法读取 Apple 照片中的“\(name)”。如果原件位于 iCloud，请检查网络后重试。"
        }
    }
}

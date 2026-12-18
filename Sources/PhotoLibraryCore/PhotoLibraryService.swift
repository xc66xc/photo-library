import Foundation
import OSLog

public actor PhotoLibraryService {
    public let paths: PhotoLibraryPaths

    private let database: SQLiteDatabase
    private let logger = Logger(subsystem: "local.xc66xc.photo-library", category: "Library")
    private let fileManager = FileManager.default

    public init(rootURL: URL = PhotoLibraryPaths.defaultRootURL) throws {
        let paths = PhotoLibraryPaths(rootURL: rootURL)
        try paths.prepare()
        self.paths = paths
        self.database = try SQLiteDatabase(url: paths.databaseURL)
        try database.migrate()
    }

    public func bootstrap() throws -> LibrarySnapshot {
        try paths.prepare()
        try paths.cleanStaging()
        return try database.fetchSnapshot()
    }

    public func snapshot() throws -> LibrarySnapshot {
        try database.fetchSnapshot()
    }

    public func importPhotos(
        from sourceURLs: [URL],
        onProgress: (@Sendable (ImportProgress) -> Void)? = nil
    ) async -> ImportResult {
        var imported: [Photo] = []
        var failures: [ImportFailure] = []

        for (index, sourceURL) in sourceURLs.enumerated() {
            if Task.isCancelled {
                logger.info("import cancelled after imported=\(imported.count)")
                break
            }
            onProgress?(
                ImportProgress(
                    completed: index,
                    total: sourceURLs.count,
                    currentFileName: sourceURL.lastPathComponent
                )
            )
            do {
                let photo = try importSinglePhoto(from: sourceURL)
                imported.append(photo)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? "导入失败。"
                failures.append(
                    ImportFailure(fileName: sourceURL.lastPathComponent, message: message)
                )
                logger.error(
                    "[error] import failed file=\(sourceURL.lastPathComponent, privacy: .public) reason=\(message, privacy: .public)"
                )
            }
        }

        onProgress?(
            ImportProgress(
                completed: imported.count + failures.count,
                total: sourceURLs.count,
                currentFileName: ""
            )
        )
        logger.info(
            "import finished imported=\(imported.count) failed=\(failures.count)"
        )
        return ImportResult(imported: imported, failures: failures)
    }

    @discardableResult
    public func createFolder(name: String, parentID: UUID?) throws -> PhotoFolder {
        let cleanName = try validateFolderName(name)
        if let parentID, try !database.folderExists(id: parentID) {
            throw PhotoLibraryError.folderNotFound
        }
        let now = Date()
        let folder = PhotoFolder(
            parentID: parentID,
            name: cleanName,
            createdAt: now,
            updatedAt: now
        )
        do {
            try database.insertFolder(folder)
        } catch SQLiteDatabaseError.constraintViolation {
            throw PhotoLibraryError.duplicateFolderName
        } catch {
            throw wrapDatabaseError(error)
        }
        logger.info("folder created id=\(folder.id.uuidString, privacy: .public)")
        return folder
    }

    public func renameFolder(id: UUID, name: String) throws {
        let cleanName = try validateFolderName(name)
        guard try database.folderExists(id: id) else {
            throw PhotoLibraryError.folderNotFound
        }
        do {
            try database.renameFolder(id: id, name: cleanName)
        } catch SQLiteDatabaseError.constraintViolation {
            throw PhotoLibraryError.duplicateFolderName
        } catch {
            throw wrapDatabaseError(error)
        }
        logger.info("folder renamed id=\(id.uuidString, privacy: .public)")
    }

    public func deleteFolder(id: UUID) throws -> FolderDeletionResult {
        do {
            let result = try database.deleteFolderSubtree(id: id)
            logger.info(
                "folder subtree deleted id=\(id.uuidString, privacy: .public) folders=\(result.removedFolderCount) unclassified=\(result.unclassifiedPhotoCount)"
            )
            return result
        } catch let error as PhotoLibraryError {
            throw error
        } catch {
            throw wrapDatabaseError(error)
        }
    }

    public func movePhotos(ids: [UUID], to folderID: UUID?) throws {
        guard !ids.isEmpty else { return }
        do {
            try database.movePhotos(ids: ids, to: folderID)
            logger.info(
                "photos moved count=\(ids.count) target=\(folderID?.uuidString ?? "unclassified", privacy: .public)"
            )
        } catch let error as PhotoLibraryError {
            throw error
        } catch {
            throw wrapDatabaseError(error)
        }
    }

    public func removePhotosFromFolders(ids: [UUID]) throws {
        try movePhotos(ids: ids, to: nil)
    }

    public func updateStory(photoID: UUID, story: String) throws {
        do {
            try database.updateStory(photoID: photoID, story: story)
            logger.info("story updated photo=\(photoID.uuidString, privacy: .public)")
        } catch {
            throw wrapDatabaseError(error)
        }
    }

    public func deletePhotos(ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        let names: [String]
        do {
            names = try database.deletePhotos(ids: ids)
        } catch {
            throw wrapDatabaseError(error)
        }

        for name in names {
            let original = paths.originalsURL.appendingPathComponent(name)
            let thumbnail = paths.thumbnailsURL.appendingPathComponent(name)
            let target = fileManager.fileExists(atPath: original.path) ? original : thumbnail
            guard fileManager.fileExists(atPath: target.path) else { continue }
            do {
                try fileManager.removeItem(at: target)
            } catch {
                logger.error(
                    "[error] photo cleanup failed file=\(target.lastPathComponent, privacy: .public)"
                )
            }
        }
        logger.info("photos deleted count=\(ids.count)")
    }

    public func export(mode: ExportMode, to destinationURL: URL) throws -> ExportResult {
        let snapshot = try database.fetchSnapshot()
        do {
            let result = try ZIPExporter.export(
                mode: mode,
                snapshot: snapshot,
                paths: paths,
                destinationURL: destinationURL
            )
            logger.info(
                "export finished mode=\(mode.rawValue, privacy: .public) photos=\(result.photoCount) folders=\(result.folderCount)"
            )
            return result
        } catch is CancellationError {
            logger.info("export cancelled")
            throw CancellationError()
        } catch let error as PhotoLibraryError {
            logger.error(
                "[error] export failed mode=\(mode.rawValue, privacy: .public) reason=\(error.localizedDescription, privacy: .public)"
            )
            throw error
        } catch {
            logger.error("[error] export failed mode=\(mode.rawValue, privacy: .public)")
            throw PhotoLibraryError.exportFailed("导出失败，请检查目标位置是否可写。")
        }
    }

    private func importSinglePhoto(from sourceURL: URL) throws -> Photo {
        let photoID = UUID()
        let originalName = sourceURL.lastPathComponent
        let storageName = "\(photoID.uuidString).\(ImageProcessor.fileExtension(for: sourceURL))"
        let thumbnailName = "\(photoID.uuidString).jpg"
        let originalDestination = paths.originalsURL.appendingPathComponent(storageName)
        let thumbnailDestination = paths.thumbnailsURL.appendingPathComponent(thumbnailName)

        let metadata: ImportedImageMetadata
        do {
            metadata = try ImageProcessor.process(
                sourceURL: sourceURL,
                originalName: originalName,
                storageName: storageName,
                thumbnailURL: thumbnailDestination
            )
        } catch {
            try? fileManager.removeItem(at: thumbnailDestination)
            throw error
        }

        do {
            try fileManager.copyItem(at: sourceURL, to: originalDestination)
            let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey])
            let photo = Photo(
                id: photoID,
                originalName: originalName,
                storageName: storageName,
                thumbnailName: thumbnailName,
                importedAt: Date(),
                capturedAt: metadata.capturedAt,
                width: metadata.width,
                height: metadata.height,
                fileSize: Int64(values.fileSize ?? 0)
            )
            do {
                try database.insertPhoto(photo)
            } catch {
                try? fileManager.removeItem(at: originalDestination)
                try? fileManager.removeItem(at: thumbnailDestination)
                throw wrapDatabaseError(error)
            }
            return photo
        } catch let error as PhotoLibraryError {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw error
        } catch {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw PhotoLibraryError.storageFailure("无法复制照片“\(originalName)”到本地照片库。")
        }
    }

    private func validateFolderName(_ name: String) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty
            || clean == "."
            || clean == ".."
            || clean.contains("/")
            || clean.contains(":")
            || clean.contains("\\") {
            throw PhotoLibraryError.invalidFolderName
        }
        return clean
    }

    private func wrapDatabaseError(_ error: Error) -> PhotoLibraryError {
        logger.error(
            "[error] database operation failed reason=\((error.localizedDescription), privacy: .public)"
        )
        return .databaseFailure("本地照片库数据库操作失败，请重试。")
    }
}

import Foundation
import OSLog
@preconcurrency import Photos
import UniformTypeIdentifiers

private enum ImportGroup {
    case photo(URL)
    case video(URL)
    case livePhoto(still: URL, motion: URL)

    var displayName: String {
        switch self {
        case .photo(let url), .video(let url):
            return url.lastPathComponent
        case .livePhoto(let still, _):
            return still.lastPathComponent
        }
    }
}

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

    public func scanDuplicates() async throws -> DuplicateScanResult {
        let scanID = UUID().uuidString
        let photos = try database.fetchPhotos()
        let activePhotos = photos.filter { !$0.isTrashed }
        var hashesByPhotoID = Dictionary(
            uniqueKeysWithValues: activePhotos.compactMap { photo in
                photo.contentHash.map { (photo.id, $0) }
            }
        )
        let missingHashes = activePhotos.filter { $0.contentHash == nil }
        logger.info(
            "duplicate scan started scan_id=\(scanID, privacy: .public) photos=\(activePhotos.count) missing_hash=\(missingHashes.count)"
        )

        var backfilledHashCount = 0
        var unreadablePhotoCount = 0

        for photo in missingHashes {
            try Task.checkCancellation()
            let stillURL = paths.originalsURL.appendingPathComponent(photo.storageName)
            let motionURL = photo.motionStorageName.map {
                paths.originalsURL.appendingPathComponent($0)
            }

            guard fileManager.fileExists(atPath: stillURL.path),
                  motionURL.map({ fileManager.fileExists(atPath: $0.path) }) ?? true else {
                unreadablePhotoCount += 1
                logger.error(
                    "[error] duplicate scan hash failed scan_id=\(scanID, privacy: .public) photo=\(photo.id.uuidString, privacy: .public) reason=original-missing"
                )
                continue
            }

            let hash: String
            do {
                let hashTask = Task.detached(priority: .utility) {
                    if let motionURL {
                        return try PhotoHasher.sha256(
                            livePhotoStill: stillURL,
                            motion: motionURL
                        )
                    }
                    return try PhotoHasher.sha256(fileAt: stillURL)
                }
                hash = try await withTaskCancellationHandler {
                    try await hashTask.value
                } onCancel: {
                    hashTask.cancel()
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                unreadablePhotoCount += 1
                let message = (error as? LocalizedError)?.errorDescription
                    ?? String(describing: error)
                logger.error(
                    "[error] duplicate scan hash failed scan_id=\(scanID, privacy: .public) photo=\(photo.id.uuidString, privacy: .public) reason=\(message, privacy: .public)"
                )
                continue
            }

            try Task.checkCancellation()
            do {
                try database.updateContentHash(photoID: photo.id, hash: hash)
            } catch {
                let wrapped = wrapDatabaseError(error)
                logger.error(
                    "[error] duplicate scan database update failed scan_id=\(scanID, privacy: .public) photo=\(photo.id.uuidString, privacy: .public) reason=\(wrapped.localizedDescription, privacy: .public)"
                )
                throw wrapped
            }
            hashesByPhotoID[photo.id] = hash
            backfilledHashCount += 1
        }

        var photosByHash: [String: [UUID]] = [:]
        for photo in activePhotos {
            guard let contentHash = hashesByPhotoID[photo.id] else { continue }
            photosByHash[contentHash, default: []].append(photo.id)
        }
        let groups = photosByHash
            .filter { $0.value.count > 1 }
            .map { DuplicateGroup(contentHash: $0.key, photoIDs: $0.value) }
            .sorted { lhs, rhs in
                lhs.contentHash < rhs.contentHash
            }
        let result = DuplicateScanResult(
            groups: groups,
            checkedPhotoCount: activePhotos.count,
            backfilledHashCount: backfilledHashCount,
            unreadablePhotoCount: unreadablePhotoCount
        )
        logger.info(
            "duplicate scan finished scan_id=\(scanID, privacy: .public) photos=\(result.checkedPhotoCount) groups=\(result.groups.count) backfilled=\(result.backfilledHashCount) unreadable=\(result.unreadablePhotoCount)"
        )
        return result
    }

    public func importPhotos(
        from sourceURLs: [URL],
        onProgress: (@Sendable (ImportProgress) -> Void)? = nil
    ) async -> ImportResult {
        let expansion = expandImportInputs(from: sourceURLs)
        let groups = makeImportGroups(from: expansion.urls)
        let totalCount = groups.count + expansion.failures.count
        var imported: [Photo] = []
        var failures = expansion.failures
        var skippedCount = 0
        let prepared: PreparedContentHashes
        do {
            prepared = try await prepareContentHashes(
                additionalTotal: totalCount,
                onProgress: onProgress
            )
        } catch is CancellationError {
            return ImportResult(
                imported: [],
                failures: failures,
                skippedCount: 0
            )
        } catch {
            let wrapped = wrapDatabaseError(error)
            return ImportResult(
                imported: [],
                failures: [
                    ImportFailure(fileName: "照片库", message: wrapped.localizedDescription)
                ]
            )
        }
        var knownHashes = prepared.hashes

        for (index, group) in groups.enumerated() {
            if Task.isCancelled {
                logger.info("import cancelled after imported=\(imported.count)")
                break
            }
            onProgress?(
                ImportProgress(
                    completed: prepared.processedCount + expansion.failures.count + index,
                    total: prepared.totalCount,
                    currentFileName: group.displayName
                )
            )
            do {
                let photo: Photo?
                switch group {
                case .photo(let url):
                    photo = try importSinglePhoto(
                        from: url,
                        knownHashes: knownHashes
                    )
                case .video(let url):
                    photo = try await importSingleVideo(
                        from: url,
                        knownHashes: knownHashes
                    )
                case .livePhoto(let still, let motion):
                    photo = try await importLivePhoto(
                        stillURL: still,
                        motionURL: motion,
                        knownHashes: knownHashes
                    )
                }
                if let photo {
                    imported.append(photo)
                    if let hash = photo.contentHash {
                        knownHashes.insert(hash)
                    }
                } else {
                    skippedCount += 1
                }
            } catch is CancellationError {
                break
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? "导入失败。"
                failures.append(
                    ImportFailure(fileName: group.displayName, message: message)
                )
                logger.error(
                    "[error] import failed file=\(group.displayName, privacy: .public) reason=\(message, privacy: .public)"
                )
            }
        }

        onProgress?(
            ImportProgress(
                completed: prepared.processedCount + imported.count + failures.count + skippedCount,
                total: prepared.totalCount,
                currentFileName: ""
            )
        )
        logger.info(
            "import finished imported=\(imported.count) skipped=\(skippedCount) failed=\(failures.count)"
        )
        return ImportResult(
            imported: imported,
            failures: failures,
            skippedCount: skippedCount
        )
    }

    private func expandImportInputs(
        from sourceURLs: [URL]
    ) -> (urls: [URL], failures: [ImportFailure]) {
        var expanded: [URL] = []
        var failures: [ImportFailure] = []

        for sourceURL in sourceURLs {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                expanded.append(sourceURL)
                continue
            }

            var folderFiles: [URL] = []
            let enumerator = fileManager.enumerator(
                at: sourceURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, _ in
                    failures.append(
                        ImportFailure(
                            fileName: url.lastPathComponent,
                            message: "无法读取这个文件夹。"
                        )
                    )
                    return true
                }
            )
            while let item = enumerator?.nextObject() as? URL {
                guard let values = try? item.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
                ),
                values.isRegularFile == true,
                values.isSymbolicLink != true,
                isStillImage(item) || isMovie(item) else {
                    continue
                }
                folderFiles.append(item)
            }

            expanded.append(
                contentsOf: folderFiles.sorted {
                    $0.standardizedFileURL.path.localizedStandardCompare(
                        $1.standardizedFileURL.path
                    ) == .orderedAscending
                }
            )
        }
        return (expanded, failures)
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

    @discardableResult
    public func trashPhotos(ids: [UUID]) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        do {
            let changed = try database.trashPhotos(ids: ids)
            logger.info(
                "photos trashed requested=\(ids.count) changed=\(changed)"
            )
            return changed
        } catch {
            throw wrapDatabaseError(error)
        }
    }

    @discardableResult
    public func restorePhotos(ids: [UUID]) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        do {
            let changed = try database.restorePhotos(ids: ids)
            logger.info(
                "photos restored requested=\(ids.count) changed=\(changed)"
            )
            return changed
        } catch {
            throw wrapDatabaseError(error)
        }
    }

    public func updateStory(photoID: UUID, story: String) throws {
        do {
            guard try database.updateStory(photoID: photoID, story: story) else {
                throw PhotoLibraryError.storageFailure("无法保存故事：该媒体已在废纸篓中或已被移除。")
            }
            logger.info("story updated photo=\(photoID.uuidString, privacy: .public)")
        } catch let error as PhotoLibraryError {
            throw error
        } catch {
            throw wrapDatabaseError(error)
        }
    }

    @discardableResult
    public func deletePhotos(ids: [UUID]) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        let names: [String]
        do {
            names = try database.deletePhotos(ids: ids)
        } catch {
            throw wrapDatabaseError(error)
        }
        let cleanupFailures = cleanupFiles(named: names)
        logger.info(
            "photos permanently deleted requested=\(ids.count) files=\(names.count) cleanup_failed=\(cleanupFailures.count)"
        )
        return cleanupFailures
    }

    @discardableResult
    public func emptyTrash() throws -> [String] {
        let names: [String]
        do {
            names = try database.emptyTrash()
        } catch {
            throw wrapDatabaseError(error)
        }
        let cleanupFailures = cleanupFiles(named: names)
        logger.info(
            "trash emptied files=\(names.count) cleanup_failed=\(cleanupFailures.count)"
        )
        return cleanupFailures
    }

    public func export(mode: ExportMode, to destinationURL: URL) throws -> ExportResult {
        let snapshot = try database.fetchSnapshot()
        let activeSnapshot = LibrarySnapshot(
            photos: snapshot.photos.filter { !$0.isTrashed },
            folders: snapshot.folders
        )
        do {
            let result = try ZIPExporter.export(
                mode: mode,
                snapshot: activeSnapshot,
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

    public func importFromApplePhotos(
        onProgress: (@Sendable (ImportProgress) -> Void)? = nil
    ) async throws -> ImportResult {
        let limitedAccess = try await requestPhotoLibraryAccess()

        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )
        let assets = PHAsset.fetchAssets(with: options)
        let existingIdentifiers: Set<String>
        do {
            existingIdentifiers = try database.fetchSourceIdentifiers()
        } catch {
            throw wrapDatabaseError(error)
        }
        let prepared = try await prepareContentHashes(
            additionalTotal: assets.count,
            onProgress: onProgress
        )

        var imported: [Photo] = []
        var failures: [ImportFailure] = []
        var skippedCount = 0
        var knownIdentifiers = existingIdentifiers
        var knownHashes = prepared.hashes

        for index in 0..<assets.count {
            if Task.isCancelled {
                break
            }
            let asset = assets.object(at: index)
            let resources = PHAssetResource.assetResources(for: asset)
            let displayName = resources.first?.originalFilename ?? "Apple 照片 \(index + 1)"
            onProgress?(
                ImportProgress(
                    completed: prepared.processedCount + index,
                    total: prepared.totalCount,
                    currentFileName: displayName
                )
            )

            if knownIdentifiers.contains(asset.localIdentifier) {
                skippedCount += 1
                continue
            }

            do {
                let photo = try await importAppleAsset(
                    asset,
                    resources: resources,
                    displayName: displayName,
                    knownHashes: knownHashes
                )
                if let photo {
                    imported.append(photo)
                    knownIdentifiers.insert(asset.localIdentifier)
                    if let hash = photo.contentHash {
                        knownHashes.insert(hash)
                    }
                } else {
                    skippedCount += 1
                }
            } catch is CancellationError {
                break
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? "导入失败。"
                failures.append(ImportFailure(fileName: displayName, message: message))
                logger.error(
                    "[error] Apple Photos import failed asset=\(asset.localIdentifier, privacy: .private) reason=\(message, privacy: .public)"
                )
            }
        }

        onProgress?(
            ImportProgress(
                    completed: prepared.processedCount + imported.count + failures.count + skippedCount,
                    total: prepared.totalCount,
                currentFileName: ""
            )
        )
        logger.info(
            "Apple Photos import finished imported=\(imported.count) skipped=\(skippedCount) failed=\(failures.count)"
        )
        return ImportResult(
            imported: imported,
            failures: failures,
            skippedCount: skippedCount,
            limitedPhotoAccess: limitedAccess
        )
    }

    private func requestPhotoLibraryAccess() async throws -> Bool {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let resolved: PHAuthorizationStatus
        switch current {
        case .authorized:
            return false
        case .limited:
            if #available(macOS 14.0, *) {
                return true
            }
            resolved = current
        case .notDetermined:
            resolved = await withCheckedContinuation { continuation in
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                    continuation.resume(returning: status)
                }
            }
        case .denied, .restricted:
            throw PhotoLibraryError.photoLibraryAccessDenied
        @unknown default:
            throw PhotoLibraryError.photoLibraryAccessDenied
        }

        if resolved == .authorized {
            return false
        }
        if #available(macOS 14.0, *), resolved == .limited {
            return true
        }
        throw PhotoLibraryError.photoLibraryAccessDenied
    }

    private func importAppleAsset(
        _ asset: PHAsset,
        resources: [PHAssetResource],
        displayName: String,
        knownHashes: Set<String>
    ) async throws -> Photo? {
        let temporaryDirectory = paths.stagingURL.appendingPathComponent(
            "apple-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        if asset.mediaType == .video {
            guard let videoResource = selectResource(
                from: resources,
                preferredTypes: [.adjustmentBaseVideo, .video, .fullSizeVideo]
            ) else {
                throw PhotoLibraryError.unreadableVideo(displayName)
            }
            let videoURL = try temporaryURL(
                for: videoResource,
                in: temporaryDirectory
            )
            try await exportResource(videoResource, to: videoURL)
            return try await importSingleVideo(
                from: videoURL,
                sourceIdentifier: asset.localIdentifier,
                knownHashes: knownHashes
            )
        }

        let isLivePhoto = asset.mediaType == .image
            && asset.mediaSubtypes.contains(.photoLive)
        if isLivePhoto {
            guard let photoResource = selectResource(
                from: resources,
                preferredTypes: [.adjustmentBasePhoto, .photo, .fullSizePhoto]
            ),
            let motionResource = selectResource(
                from: resources,
                preferredTypes: [
                    .adjustmentBasePairedVideo,
                    .pairedVideo,
                    .fullSizePairedVideo
                ]
            ) else {
                throw PhotoLibraryError.unreadableVideo(displayName)
            }

            let photoURL = try temporaryURL(for: photoResource, in: temporaryDirectory)
            let motionURL = try temporaryURL(for: motionResource, in: temporaryDirectory)
            try await exportResource(photoResource, to: photoURL)
            try await exportResource(motionResource, to: motionURL)
            return try await importLivePhoto(
                stillURL: photoURL,
                motionURL: motionURL,
                sourceIdentifier: asset.localIdentifier,
                knownHashes: knownHashes
            )
        }

        guard asset.mediaType == .image,
              let photoResource = selectResource(
                  from: resources,
                  preferredTypes: [.adjustmentBasePhoto, .photo, .fullSizePhoto]
              ) else {
            throw PhotoLibraryError.unreadableImage(displayName)
        }
        let photoURL = try temporaryURL(for: photoResource, in: temporaryDirectory)
        try await exportResource(photoResource, to: photoURL)
        return try importSinglePhoto(
            from: photoURL,
            sourceIdentifier: asset.localIdentifier,
            knownHashes: knownHashes
        )
    }

    private func selectResource(
        from resources: [PHAssetResource],
        preferredTypes: [PHAssetResourceType]
    ) -> PHAssetResource? {
        for type in preferredTypes {
            if let resource = resources.first(where: { $0.type == type }) {
                return resource
            }
        }
        return nil
    }

    private func temporaryURL(
        for resource: PHAssetResource,
        in directory: URL
    ) throws -> URL {
        var filename = URL(fileURLWithPath: resource.originalFilename).lastPathComponent
        filename = filename
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        if filename.isEmpty {
            filename = "ApplePhoto-\(UUID().uuidString)"
        }
        if URL(fileURLWithPath: filename).pathExtension.isEmpty,
           let type = UTType(resource.uniformTypeIdentifier),
           let fileExtension = type.preferredFilenameExtension {
            filename += ".\(fileExtension)"
        }
        var destination = directory.appendingPathComponent(filename)
        if fileManager.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(UUID().uuidString)-\(filename)")
        }
        return destination
    }

    private func exportResource(
        _ resource: PHAssetResource,
        to destinationURL: URL
    ) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let resourceName = resource.originalFilename
        let requestState = PhotoResourceRequestState()

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
                    continuation.resume(
                        throwing: PhotoLibraryError.storageFailure("无法创建 Apple 照片临时文件。")
                    )
                    return
                }
                let handle: FileHandle
                do {
                    handle = try FileHandle(forWritingTo: destinationURL)
                } catch {
                    continuation.resume(
                        throwing: PhotoLibraryError.storageFailure("无法写入 Apple 照片临时文件。")
                    )
                    return
                }
                let writeState = PhotoResourceWriteState()
                let manager = PHAssetResourceManager.default()
                let requestID = manager.requestData(
                    for: resource,
                    options: options
                ) { data in
                    writeState.write(data, to: handle)
                } completionHandler: { error in
                    try? handle.close()
                    if requestState.finish() {
                        continuation.resume(throwing: CancellationError())
                    } else if writeState.finish() != nil {
                        continuation.resume(
                            throwing: PhotoLibraryError.photoLibraryResourceUnavailable(
                                resourceName
                            )
                        )
                    } else if error != nil {
                        continuation.resume(
                            throwing: PhotoLibraryError.photoLibraryResourceUnavailable(
                                resourceName
                            )
                        )
                    } else {
                        continuation.resume()
                    }
                }
                if requestState.register(requestID) {
                    manager.cancelDataRequest(requestID)
                }
            }
        } onCancel: {
            if let requestID = requestState.cancel() {
                PHAssetResourceManager.default().cancelDataRequest(requestID)
            }
        }
    }

    private struct PreparedContentHashes {
        let hashes: Set<String>
        let processedCount: Int
        let totalCount: Int
    }

    private func prepareContentHashes(
        additionalTotal: Int,
        onProgress: (@Sendable (ImportProgress) -> Void)?
    ) async throws -> PreparedContentHashes {
        let photos = try database.fetchPhotos()
        var hashes = Set<String>()
        var missing: [Photo] = []

        for photo in photos {
            let stillURL = paths.originalsURL.appendingPathComponent(photo.storageName)
            guard fileManager.fileExists(atPath: stillURL.path) else { continue }
            if let motionStorageName = photo.motionStorageName {
                let motionURL = paths.originalsURL.appendingPathComponent(motionStorageName)
                guard fileManager.fileExists(atPath: motionURL.path) else { continue }
            }
            if let contentHash = photo.contentHash {
                hashes.insert(contentHash)
            } else {
                missing.append(photo)
            }
        }

        let totalCount = missing.count + additionalTotal
        for (index, photo) in missing.enumerated() {
            try Task.checkCancellation()
            onProgress?(
                ImportProgress(
                    completed: index,
                    total: totalCount,
                    currentFileName: "正在检查已有媒体：\(photo.originalName)"
                )
            )
            do {
                let hash = try contentHash(forStored: photo)
                try database.updateContentHash(photoID: photo.id, hash: hash)
                hashes.insert(hash)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                logger.error(
                    "[error] content hash backfill failed photo=\(photo.id.uuidString, privacy: .public)"
                )
            }
        }
        return PreparedContentHashes(
            hashes: hashes,
            processedCount: missing.count,
            totalCount: totalCount
        )
    }

    private func contentHash(forStored photo: Photo) throws -> String {
        let stillURL = paths.originalsURL.appendingPathComponent(photo.storageName)
        if let motionStorageName = photo.motionStorageName {
            let motionURL = paths.originalsURL.appendingPathComponent(motionStorageName)
            return try PhotoHasher.sha256(livePhotoStill: stillURL, motion: motionURL)
        }
        return try PhotoHasher.sha256(fileAt: stillURL)
    }

    private func makeImportGroups(from urls: [URL]) -> [ImportGroup] {
        var groups: [ImportGroup] = []
        var consumed = Set<Int>()

        for index in urls.indices where !consumed.contains(index) {
            let stillURL = urls[index]
            guard isStillImage(stillURL) else { continue }
            if let motionIndex = urls.indices.first(where: { candidateIndex in
                !consumed.contains(candidateIndex)
                    && candidateIndex != index
                    && urls[candidateIndex].pathExtension.lowercased() == "mov"
                    && isLivePhotoPair(stillURL, urls[candidateIndex])
            }) {
                groups.append(.livePhoto(still: stillURL, motion: urls[motionIndex]))
                consumed.insert(index)
                consumed.insert(motionIndex)
            } else {
                groups.append(.photo(stillURL))
                consumed.insert(index)
            }
        }

        for index in urls.indices where !consumed.contains(index) {
            let url = urls[index]
            groups.append(isMovie(url) ? .video(url) : .photo(url))
        }
        return groups
    }

    private func isStillImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    private func isMovie(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .movie)
    }

    private func isLivePhotoPair(_ stillURL: URL, _ motionURL: URL) -> Bool {
        stillURL.standardizedFileURL.deletingLastPathComponent()
            == motionURL.standardizedFileURL.deletingLastPathComponent()
            && stillURL.deletingPathExtension().lastPathComponent.lowercased()
                == motionURL.deletingPathExtension().lastPathComponent.lowercased()
    }

    private func importSinglePhoto(
        from sourceURL: URL,
        sourceIdentifier: String? = nil,
        knownHashes: Set<String>
    ) throws -> Photo? {
        let photoID = UUID()
        let originalName = sourceURL.lastPathComponent
        let storageName = "\(photoID.uuidString).\(ImageProcessor.fileExtension(for: sourceURL))"
        let thumbnailName = "\(photoID.uuidString).jpg"
        let originalDestination = paths.originalsURL.appendingPathComponent(storageName)
        let thumbnailDestination = paths.thumbnailsURL.appendingPathComponent(thumbnailName)

        do {
            try fileManager.copyItem(at: sourceURL, to: originalDestination)
            let contentHash = try PhotoHasher.sha256(fileAt: originalDestination)
            if knownHashes.contains(contentHash) {
                try? fileManager.removeItem(at: originalDestination)
                return nil
            }
            let metadata = try ImageProcessor.process(
                sourceURL: originalDestination,
                originalName: originalName,
                storageName: storageName,
                thumbnailURL: thumbnailDestination
            )
            let values = try originalDestination.resourceValues(forKeys: [.fileSizeKey])
            let photo = Photo(
                id: photoID,
                originalName: originalName,
                storageName: storageName,
                thumbnailName: thumbnailName,
                importedAt: Date(),
                capturedAt: metadata.capturedAt,
                width: metadata.width,
                height: metadata.height,
                fileSize: Int64(values.fileSize ?? 0),
                sourceIdentifier: sourceIdentifier,
                contentHash: contentHash
            )
            do {
                try database.insertPhoto(photo)
            } catch {
                try? fileManager.removeItem(at: originalDestination)
                try? fileManager.removeItem(at: thumbnailDestination)
                throw wrapDatabaseError(error)
            }
            return photo
        } catch is CancellationError {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw CancellationError()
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

    private func importSingleVideo(
        from sourceURL: URL,
        sourceIdentifier: String? = nil,
        knownHashes: Set<String>
    ) async throws -> Photo? {
        let photoID = UUID()
        let originalName = sourceURL.lastPathComponent
        let storageName = "\(photoID.uuidString).\(ImageProcessor.fileExtension(for: sourceURL))"
        let thumbnailName = "\(photoID.uuidString).jpg"
        let originalDestination = paths.originalsURL.appendingPathComponent(storageName)
        let thumbnailDestination = paths.thumbnailsURL.appendingPathComponent(thumbnailName)

        do {
            try fileManager.copyItem(at: sourceURL, to: originalDestination)
            let contentHash = try PhotoHasher.sha256(fileAt: originalDestination)
            if knownHashes.contains(contentHash) {
                try? fileManager.removeItem(at: originalDestination)
                return nil
            }
            let metadata = try await VideoProcessor.process(
                sourceURL: originalDestination,
                originalName: originalName,
                thumbnailURL: thumbnailDestination
            )
            let values = try originalDestination.resourceValues(forKeys: [.fileSizeKey])
            let photo = Photo(
                id: photoID,
                originalName: originalName,
                storageName: storageName,
                thumbnailName: thumbnailName,
                importedAt: Date(),
                capturedAt: metadata.capturedAt,
                width: metadata.width,
                height: metadata.height,
                fileSize: Int64(values.fileSize ?? 0),
                mediaKind: .video,
                duration: metadata.duration,
                sourceIdentifier: sourceIdentifier,
                contentHash: contentHash
            )
            do {
                try database.insertPhoto(photo)
            } catch {
                try? fileManager.removeItem(at: originalDestination)
                try? fileManager.removeItem(at: thumbnailDestination)
                throw wrapDatabaseError(error)
            }
            return photo
        } catch is CancellationError {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw CancellationError()
        } catch let error as PhotoLibraryError {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw error
        } catch {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw PhotoLibraryError.storageFailure("无法复制视频“\(originalName)”到本地照片库。")
        }
    }

    private func importLivePhoto(
        stillURL: URL,
        motionURL: URL,
        sourceIdentifier: String? = nil,
        knownHashes: Set<String>
    ) async throws -> Photo? {
        let photoID = UUID()
        let originalName = stillURL.lastPathComponent
        let storageName = "\(photoID.uuidString).\(ImageProcessor.fileExtension(for: stillURL))"
        let motionStorageName = "\(photoID.uuidString)-motion.mov"
        let thumbnailName = "\(photoID.uuidString).jpg"
        let originalDestination = paths.originalsURL.appendingPathComponent(storageName)
        let motionDestination = paths.originalsURL.appendingPathComponent(motionStorageName)
        let thumbnailDestination = paths.thumbnailsURL.appendingPathComponent(thumbnailName)

        do {
            try fileManager.copyItem(at: stillURL, to: originalDestination)
            try fileManager.copyItem(at: motionURL, to: motionDestination)
            let contentHash = try PhotoHasher.sha256(
                livePhotoStill: originalDestination,
                motion: motionDestination
            )
            if knownHashes.contains(contentHash) {
                try? fileManager.removeItem(at: originalDestination)
                try? fileManager.removeItem(at: motionDestination)
                return nil
            }
            let imageMetadata = try ImageProcessor.process(
                sourceURL: originalDestination,
                originalName: originalName,
                storageName: storageName,
                thumbnailURL: thumbnailDestination
            )
            let motionMetadata = try await VideoProcessor.process(
                sourceURL: motionDestination,
                originalName: motionURL.lastPathComponent,
                thumbnailURL: nil
            )
            let stillSize = try originalDestination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let motionSize = try motionDestination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let photo = Photo(
                id: photoID,
                originalName: originalName,
                storageName: storageName,
                thumbnailName: thumbnailName,
                importedAt: Date(),
                capturedAt: imageMetadata.capturedAt ?? motionMetadata.capturedAt,
                width: imageMetadata.width,
                height: imageMetadata.height,
                fileSize: Int64(stillSize + motionSize),
                mediaKind: .livePhoto,
                motionStorageName: motionStorageName,
                motionOriginalName: motionURL.lastPathComponent,
                duration: motionMetadata.duration,
                sourceIdentifier: sourceIdentifier,
                contentHash: contentHash
            )
            do {
                try database.insertPhoto(photo)
            } catch {
                try? fileManager.removeItem(at: originalDestination)
                try? fileManager.removeItem(at: motionDestination)
                try? fileManager.removeItem(at: thumbnailDestination)
                throw wrapDatabaseError(error)
            }
            return photo
        } catch is CancellationError {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: motionDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw CancellationError()
        } catch let error as PhotoLibraryError {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: motionDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw error
        } catch {
            try? fileManager.removeItem(at: originalDestination)
            try? fileManager.removeItem(at: motionDestination)
            try? fileManager.removeItem(at: thumbnailDestination)
            throw PhotoLibraryError.storageFailure("无法复制实况照片“\(originalName)”到本地照片库。")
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

    private func cleanupFiles(named names: [String]) -> [String] {
        var failed = Set<String>()
        for name in Set(names) {
            for target in [
                paths.originalsURL.appendingPathComponent(name),
                paths.thumbnailsURL.appendingPathComponent(name)
            ] {
                guard fileManager.fileExists(atPath: target.path) else { continue }
                do {
                    try fileManager.removeItem(at: target)
                } catch {
                    logger.error(
                        "[error] photo cleanup failed file=\(target.lastPathComponent, privacy: .public)"
                    )
                    failed.insert(target.path)
                }
            }
        }
        return failed.sorted()
    }

    private func wrapDatabaseError(_ error: Error) -> PhotoLibraryError {
        logger.error(
            "[error] database operation failed reason=\((error.localizedDescription), privacy: .public)"
        )
        return .databaseFailure("本地照片库数据库操作失败，请重试。")
    }
}

private final class PhotoResourceRequestState: @unchecked Sendable {
    private let lock = NSLock()
    private var requestID: PHAssetResourceDataRequestID?
    private var cancelled = false
    private var finished = false

    func register(_ requestID: PHAssetResourceDataRequestID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        self.requestID = requestID
        return cancelled || finished
    }

    func cancel() -> PHAssetResourceDataRequestID? {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return nil }
        cancelled = true
        return requestID
    }

    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        requestID = nil
        return cancelled
    }
}

private final class PhotoResourceWriteState: @unchecked Sendable {
    private let lock = NSLock()
    private var error: Error?

    func write(_ data: Data, to handle: FileHandle) {
        lock.lock()
        defer { lock.unlock() }
        guard error == nil else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            self.error = error
        }
    }

    func finish() -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return error
    }
}

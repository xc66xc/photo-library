import AppKit
import Foundation
import OSLog
import PhotoLibraryCore
import SwiftUI
import UniformTypeIdentifiers

enum PhotoFilter: String, CaseIterable, Identifiable {
    case all
    case classified
    case unclassified
    case duplicates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .classified: return "已分类"
        case .unclassified: return "未分类"
        case .duplicates: return "重复"
        }
    }
}

enum StorySaveState {
    case saved
    case saving
    case failed
}

struct AppAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var opensPhotoSettings = false
}

struct FolderEditorRequest: Identifiable {
    enum Mode {
        case create(parentID: UUID?)
        case rename(PhotoFolder)
    }

    let id = UUID()
    let mode: Mode

    var title: String {
        switch mode {
        case .create: return "新建分类文件夹"
        case .rename: return "重命名文件夹"
        }
    }

    var confirmTitle: String {
        switch mode {
        case .create: return "新建"
        case .rename: return "保存"
        }
    }

    var initialName: String {
        switch mode {
        case .create: return ""
        case .rename(let folder): return folder.name
        }
    }
}

struct MovePhotosRequest: Identifiable {
    let id = UUID()
    let photoIDs: [UUID]
}

struct DeleteFolderRequest: Identifiable {
    let id = UUID()
    let folder: PhotoFolder
    let childFolderCount: Int
    let photoCount: Int
    let trashedPhotoCount: Int
}

struct DeletePhotosRequest: Identifiable {
    let id = UUID()
    let photoIDs: [UUID]
    let isEmptyTrash: Bool

    init(photoIDs: [UUID], isEmptyTrash: Bool = false) {
        self.photoIDs = photoIDs
        self.isEmptyTrash = isEmptyTrash
    }
}

struct ExportSheetRequest: Identifiable {
    let id = UUID()
    let mode: ExportMode
}

@MainActor
final class PhotoLibraryViewModel: ObservableObject {
    @Published private(set) var snapshot = LibrarySnapshot.empty {
        didSet { rebuildSnapshotCaches() }
    }
    @Published private(set) var isBootstrapping = true
    @Published private(set) var isImporting = false
    @Published private(set) var isExporting = false
    @Published private(set) var importProgress: ImportProgress?
    @Published private(set) var storySaveState: StorySaveState = .saved
    @Published private(set) var isDuplicateScanning = false
    @Published private(set) var duplicateGroups: [DuplicateGroup] = []
    @Published private(set) var duplicatePhotoIDs = Set<UUID>()
    @Published private(set) var lastDuplicateScanAt: Date?
    @Published var selectedPhotoIDs = Set<UUID>()
    @Published var isMultiSelecting = false
    @Published var activeFolderID: UUID?
    @Published var isTrashSelected = false
    @Published var filter: PhotoFilter = .all
    @Published var expandedFolderIDs = Set<UUID>()
    @Published var storyDraft = ""
    @Published var alert: AppAlert?
    @Published var folderEditorRequest: FolderEditorRequest?
    @Published var moveRequest: MovePhotosRequest?
    @Published var deleteFolderRequest: DeleteFolderRequest?
    @Published var deletePhotosRequest: DeletePhotosRequest?
    @Published var exportSheetRequest: ExportSheetRequest?

    let paths: PhotoLibraryPaths

    private let service: PhotoLibraryService?
    private let logger = Logger(
        subsystem: "local.xc66xc.photo-library",
        category: "DuplicateScan"
    )
    private let duplicateScanInitialDelayNanoseconds: UInt64 = 10_000_000_000
    private let duplicateScanIntervalNanoseconds: UInt64 = 30 * 60 * 1_000_000_000
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let previewCache = NSCache<NSString, NSImage>()
    private var selectionAnchorID: UUID?
    private var pendingStories: [UUID: String] = [:]
    private var failedStoryIDs = Set<UUID>()
    private var storySaveTasks: [UUID: Task<Void, Never>] = [:]
    private var importTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var duplicateMonitorTask: Task<Void, Never>?
    private var cachedActivePhotos: [Photo] = []
    private var cachedTrashedPhotos: [Photo] = []
    private var cachedClassifiedCount = 0
    private var cachedTrashTotalBytes: Int64 = 0
    private var cachedTotalOriginalBytes: Int64 = 0

    init(rootURL: URL = PhotoLibraryPaths.defaultRootURL) {
        paths = PhotoLibraryPaths(rootURL: rootURL)
        thumbnailCache.countLimit = 350
        previewCache.countLimit = 3
        do {
            service = try PhotoLibraryService(rootURL: rootURL)
        } catch {
            service = nil
            alert = AppAlert(
                title: "无法打开照片库",
                message: (error as? LocalizedError)?.errorDescription
                    ?? "本地照片库初始化失败，请检查目录权限。"
            )
        }
    }

    var activePhotos: [Photo] { cachedActivePhotos }
    var trashedPhotos: [Photo] { cachedTrashedPhotos }
    var totalPhotoCount: Int { cachedActivePhotos.count }
    var classifiedCount: Int { cachedClassifiedCount }
    var unclassifiedCount: Int { totalPhotoCount - classifiedCount }
    var duplicateCount: Int { duplicatePhotoIDs.count }
    var trashCount: Int { cachedTrashedPhotos.count }
    var trashTotalBytes: Int64 { cachedTrashTotalBytes }
    var storedPhotoCount: Int { snapshot.photos.count }
    var totalOriginalBytes: Int64 { cachedTotalOriginalBytes }
    var duplicateScanHelpText: String {
        let action = "立即检查内容完全相同的重复媒体；后台每 30 分钟自动检查"
        guard let lastDuplicateScanAt else { return action }
        return "上次检查：\(formattedDate(lastDuplicateScanAt))。\(action)"
    }

    var visiblePhotos: [Photo] {
        if isTrashSelected {
            return trashedPhotos
        }
        var result = activePhotos
        if let activeFolderID {
            result = result.filter { $0.folderID == activeFolderID }
        }
        switch filter {
        case .all:
            return result
        case .classified:
            return result.filter { $0.folderID != nil }
        case .unclassified:
            return result.filter { $0.folderID == nil }
        case .duplicates:
            return result.filter { duplicatePhotoIDs.contains($0.id) }
        }
    }

    var selectedPhotos: [Photo] {
        snapshot.photos.filter { selectedPhotoIDs.contains($0.id) }
    }

    var singleSelectedPhoto: Photo? {
        guard !isMultiSelecting,
              selectedPhotoIDs.count == 1,
              let id = selectedPhotoIDs.first else { return nil }
        return snapshot.photos.first { $0.id == id }
    }

    var activeFolder: PhotoFolder? {
        guard let activeFolderID else { return nil }
        return snapshot.folders.first { $0.id == activeFolderID }
    }

    var currentTitle: String {
        if isTrashSelected { return "废纸篓" }
        return activeFolder?.name ?? "所有媒体"
    }

    var currentTitleDetail: String? {
        if isTrashSelected {
            return "原文件夹已删除则恢复到未分类；永久删除会移除本地原件。"
        }
        guard let activeFolderID else { return nil }
        return snapshot.folderPath(for: activeFolderID)
    }

    var hasExpandedFolders: Bool {
        !expandedFolderIDs.isEmpty
    }

    var canToggleAllFolders: Bool {
        snapshot.folders.contains { $0.parentID != nil }
    }

    func bootstrap() async {
        guard let service else {
            isBootstrapping = false
            return
        }
        var didBootstrap = false
        do {
            snapshot = try await service.bootstrap()
            refreshDuplicateMatchesFromSnapshot()
            let parentIDs = Set(snapshot.folders.compactMap(\.parentID))
            expandedFolderIDs = Set(
                snapshot.folders
                    .filter { $0.parentID == nil && parentIDs.contains($0.id) }
                    .map(\.id)
            )
            didBootstrap = true
        } catch {
            showError(error, title: "无法载入照片库")
        }
        isBootstrapping = false
        if didBootstrap {
            scheduleDuplicateMonitorIfNeeded()
        }
    }

    func startManualDuplicateScan() {
        guard !isDuplicateScanning, !isImporting, !isExporting else { return }
        Task { [weak self] in
            await self?.performDuplicateScan(showCompletionAlert: true)
        }
    }

    func setFilter(_ newFilter: PhotoFilter) {
        isTrashSelected = false
        if newFilter == .duplicates {
            activeFolderID = nil
        }
        filter = newFilter
    }

    func childFolders(of parentID: UUID?) -> [PhotoFolder] {
        snapshot.children(of: parentID)
    }

    func folderPath(for folderID: UUID?) -> String? {
        snapshot.folderPath(for: folderID)
    }

    func photoCount(in folder: PhotoFolder) -> Int {
        let ids = snapshot.descendantFolderIDs(of: folder.id).union([folder.id])
        return snapshot.photos.filter { photo in
            guard !photo.isTrashed else { return false }
            guard let folderID = photo.folderID else { return false }
            return ids.contains(folderID)
        }.count
    }

    func numberOfDirectChildFolders(of folder: PhotoFolder) -> Int {
        snapshot.folders.filter { $0.parentID == folder.id }.count
    }

    func selectFolder(_ id: UUID?) {
        isMultiSelecting = false
        isTrashSelected = false
        activeFolderID = id
        filter = .all
        selectedPhotoIDs.removeAll()
        selectionAnchorID = nil
        syncStoryDraftFromSelection()
    }

    func selectTrash() {
        isMultiSelecting = false
        isTrashSelected = true
        activeFolderID = nil
        filter = .all
        selectedPhotoIDs.removeAll()
        selectionAnchorID = nil
        syncStoryDraftFromSelection()
    }

    func toggleFolderExpansion(_ id: UUID) {
        if expandedFolderIDs.contains(id) {
            expandedFolderIDs.subtract(
                snapshot.descendantFolderIDs(of: id).union([id])
            )
        } else {
            expandedFolderIDs.insert(id)
        }
    }

    func toggleAllFolders() {
        if expandedFolderIDs.isEmpty {
            let parentIDs = Set(snapshot.folders.compactMap(\.parentID))
            expandedFolderIDs = Set(
                snapshot.folders
                    .filter { $0.parentID == nil && parentIDs.contains($0.id) }
                    .map(\.id)
            )
        } else {
            expandedFolderIDs.removeAll()
        }
    }

    func isFolderExpanded(_ id: UUID) -> Bool {
        expandedFolderIDs.contains(id)
    }

    func toggleMultiSelectMode() {
        isMultiSelecting.toggle()
        if !isMultiSelecting {
            selectedPhotoIDs.removeAll()
            selectionAnchorID = nil
            syncStoryDraftFromSelection()
        }
    }

    func selectPhoto(_ photo: Photo, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) || (isMultiSelecting && !modifiers.contains(.shift)) {
            if selectedPhotoIDs.contains(photo.id) {
                selectedPhotoIDs.remove(photo.id)
                if selectionAnchorID == photo.id {
                    selectionAnchorID = selectedPhotoIDs.first
                }
            } else {
                selectedPhotoIDs.insert(photo.id)
                selectionAnchorID = photo.id
            }
        } else if modifiers.contains(.shift),
                  let anchorID = selectionAnchorID,
                  let anchorIndex = visiblePhotos.firstIndex(where: { $0.id == anchorID }),
                  let targetIndex = visiblePhotos.firstIndex(where: { $0.id == photo.id }) {
            let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
            selectedPhotoIDs = Set(visiblePhotos[range].map(\.id))
        } else {
            selectedPhotoIDs = [photo.id]
            selectionAnchorID = photo.id
        }
        syncStoryDraftFromSelection()
    }

    func clearSelection() {
        isMultiSelecting = false
        selectedPhotoIDs.removeAll()
        selectionAnchorID = nil
        syncStoryDraftFromSelection()
    }

    func editStory(_ text: String) {
        guard let photo = singleSelectedPhoto else { return }
        storyDraft = text
        storySaveState = .saving
        pendingStories[photo.id] = text
        failedStoryIDs.remove(photo.id)
        if let index = snapshot.photos.firstIndex(where: { $0.id == photo.id }) {
            snapshot.photos[index].story = text
        }
        storySaveTasks[photo.id]?.cancel()
        storySaveTasks[photo.id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            _ = await self?.persistStory(photoID: photo.id)
        }
    }

    @discardableResult
    func flushPendingStory() async -> Bool {
        let photoIDs = Array(pendingStories.keys)
        for id in photoIDs {
            storySaveTasks[id]?.cancel()
            storySaveTasks.removeValue(forKey: id)
        }
        var allSaved = true
        for id in photoIDs {
            if !(await persistStory(photoID: id)) {
                allSaved = false
            }
        }
        return allSaved
    }

    func retryStorySave() {
        guard let photo = singleSelectedPhoto else { return }
        if pendingStories[photo.id] == nil {
            pendingStories[photo.id] = storyDraft
        }
        failedStoryIDs.remove(photo.id)
        storySaveState = .saving
        Task { [weak self] in
            _ = await self?.persistStory(photoID: photo.id)
        }
    }

    func presentCreateRootFolder() {
        folderEditorRequest = FolderEditorRequest(mode: .create(parentID: nil))
    }

    func presentCreateChildFolder(parentID: UUID) {
        folderEditorRequest = FolderEditorRequest(mode: .create(parentID: parentID))
    }

    func presentRenameFolder(_ folder: PhotoFolder) {
        folderEditorRequest = FolderEditorRequest(mode: .rename(folder))
    }

    func submitFolderEditor(name: String) async -> Bool {
        guard let request = folderEditorRequest, let service else { return false }
        do {
            switch request.mode {
            case .create(let parentID):
                _ = try await service.createFolder(name: name, parentID: parentID)
                if let parentID {
                    expandedFolderIDs.insert(parentID)
                }
            case .rename(let folder):
                try await service.renameFolder(id: folder.id, name: name)
            }
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
            pruneExpandedFolders()
            folderEditorRequest = nil
            return true
        } catch {
            showError(error, title: "无法保存文件夹")
            return false
        }
    }

    func presentDeleteFolder(_ folder: PhotoFolder) {
        let descendantIDs = snapshot.descendantFolderIDs(of: folder.id).union([folder.id])
        let activeCount = snapshot.photos.filter { photo in
            guard !photo.isTrashed, let folderID = photo.folderID else { return false }
            return descendantIDs.contains(folderID)
        }.count
        let trashedCount = snapshot.photos.filter { photo in
            guard photo.isTrashed, let folderID = photo.folderID else { return false }
            return descendantIDs.contains(folderID)
        }.count
        deleteFolderRequest = DeleteFolderRequest(
            folder: folder,
            childFolderCount: snapshot.descendantFolderIDs(of: folder.id).count,
            photoCount: activeCount,
            trashedPhotoCount: trashedCount
        )
    }

    func confirmDeleteFolder(_ request: DeleteFolderRequest) async {
        guard let service else { return }
        await flushPendingStory()
        let deletedIDs = snapshot.descendantFolderIDs(of: request.folder.id)
            .union([request.folder.id])
        do {
            let result = try await service.deleteFolder(id: request.folder.id)
            if let activeFolderID, deletedIDs.contains(activeFolderID) {
                self.activeFolderID = nil
            }
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
            pruneExpandedFolders()
            selectedPhotoIDs = selectedPhotoIDs.filter { id in
                snapshot.photos.contains { $0.id == id }
            }
            deleteFolderRequest = nil
            var message = "已删除 \(result.removedFolderCount) 个文件夹，\(result.unclassifiedPhotoCount) 项正常媒体已回到“未分类”。"
            if result.trashedPhotoCount > 0 {
                message += "另有 \(result.trashedPhotoCount) 项废纸篓媒体在恢复时会进入“未分类”。"
            }
            alert = AppAlert(
                title: "文件夹已删除",
                message: message
            )
        } catch {
            showError(error, title: "无法删除文件夹")
        }
    }

    func presentMoveSheet(photoIDs: [UUID]) {
        guard !photoIDs.isEmpty else { return }
        guard !snapshot.folders.isEmpty else {
            alert = AppAlert(
                title: "还没有分类文件夹",
                message: "请先在左侧点击“+”建立分类文件夹，然后再为媒体选择分类。"
            )
            return
        }
        moveRequest = MovePhotosRequest(photoIDs: photoIDs)
    }

    func movePhotos(ids: [UUID], to folderID: UUID) async -> Bool {
        guard let service else { return false }
        await flushPendingStory()
        do {
            try await service.movePhotos(ids: ids, to: folderID)
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
            if isMultiSelecting || ids.count > 1 {
                isMultiSelecting = false
                selectedPhotoIDs.removeAll()
                selectionAnchorID = nil
                syncStoryDraftFromSelection()
            }
            moveRequest = nil
            return true
        } catch {
            showError(error, title: "无法更换文件夹")
            return false
        }
    }

    func removePhotosFromFolders(ids: [UUID]) async {
        guard let service else { return }
        await flushPendingStory()
        do {
            try await service.removePhotosFromFolders(ids: ids)
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
        } catch {
            showError(error, title: "无法移出分类")
        }
    }

    func trashPhotos(ids: [UUID]) async {
        guard let service, !ids.isEmpty else { return }
        guard await flushPendingStory() else { return }
        do {
            try await service.trashPhotos(ids: ids)
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
            clearSelection()
        } catch {
            showError(error, title: "无法移到废纸篓")
        }
    }

    func restorePhotos(ids: [UUID]) async {
        guard let service, !ids.isEmpty else { return }
        do {
            try await service.restorePhotos(ids: ids)
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
            clearSelection()
        } catch {
            showError(error, title: "无法恢复媒体")
        }
    }

    func presentDeletePhotos(ids: [UUID]) {
        let trashIDs = Set(trashedPhotos.map(\.id))
        let validIDs = ids.filter { trashIDs.contains($0) }
        guard !validIDs.isEmpty else { return }
        deletePhotosRequest = DeletePhotosRequest(photoIDs: validIDs)
    }

    func presentEmptyTrash() {
        let ids = trashedPhotos.map(\.id)
        guard !ids.isEmpty else { return }
        deletePhotosRequest = DeletePhotosRequest(photoIDs: ids, isEmptyTrash: true)
    }

    func confirmDeletePhotos(_ request: DeletePhotosRequest) async {
        guard let service else { return }
        await flushPendingStory()
        do {
            let cleanupFailures: [String]
            if request.isEmptyTrash {
                cleanupFailures = try await service.emptyTrash()
            } else {
                cleanupFailures = try await service.deletePhotos(ids: request.photoIDs)
            }
            for id in request.photoIDs {
                storySaveTasks[id]?.cancel()
                storySaveTasks.removeValue(forKey: id)
                pendingStories.removeValue(forKey: id)
                failedStoryIDs.remove(id)
            }
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
            clearSelection()
            deletePhotosRequest = nil
            if !cleanupFailures.isEmpty {
                alert = AppAlert(
                    title: "媒体记录已删除，但文件清理未完成",
                    message: "有 \(cleanupFailures.count) 个本地文件未能移除，请检查照片库目录权限。"
                )
            }
        } catch {
            showError(error, title: "无法删除媒体")
        }
    }

    func chooseAndImport() {
        let panel = NSOpenPanel()
        panel.title = "选择要导入的照片或视频"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.image, .movie]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard !urls.isEmpty else { return }
        importTask = Task { [weak self] in
            await self?.importPhotos(from: urls)
        }
    }

    func chooseFolderAndImport() {
        let panel = NSOpenPanel()
        panel.title = "选择要导入的文件夹"
        panel.prompt = "导入整个文件夹"
        panel.message = "文件夹及子文件夹中的照片、视频和 Live Photo 都会导入到“未分类”。"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard !urls.isEmpty else { return }
        importTask = Task { [weak self] in
            await self?.importPhotos(from: urls)
        }
    }

    func startApplePhotosImport() {
        guard !isImporting, !isExporting else { return }
        importTask = Task { [weak self] in
            await self?.importFromApplePhotos()
        }
    }

    func cancelImport() {
        importTask?.cancel()
    }

    func presentExportSheet(mode: ExportMode) {
        exportSheetRequest = ExportSheetRequest(mode: mode)
    }

    func chooseExportDestination(mode: ExportMode) {
        let panel = NSSavePanel()
        panel.title = mode == .all ? "全量导出" : "分类导出"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let prefix = mode == .all ? "媒体全量导出" : "媒体分类导出"
        panel.nameFieldStringValue = "\(prefix)-\(formatter.string(from: Date())).zip"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        exportSheetRequest = nil
        exportTask = Task { [weak self] in
            await self?.export(mode: mode, to: destination)
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    func openLibraryFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.rootURL])
    }

    func openPhotoPrivacySettings() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"
        ) {
            NSWorkspace.shared.open(url)
        }
    }

    func thumbnail(for photo: Photo) async -> NSImage? {
        if let cached = thumbnailCache.object(forKey: photo.thumbnailName as NSString) {
            return cached
        }
        let url = paths.thumbnailsURL.appendingPathComponent(photo.thumbnailName)
        let data = await Task.detached(priority: .utility) {
            try? Data(contentsOf: url, options: [.mappedIfSafe])
        }.value
        guard let data, let image = NSImage(data: data) else { return nil }
        thumbnailCache.setObject(image, forKey: photo.thumbnailName as NSString)
        return image
    }

    func originalPreview(for photo: Photo) async -> NSImage? {
        if let cached = previewCache.object(forKey: photo.id.uuidString as NSString) {
            return cached
        }
        let url = paths.originalsURL.appendingPathComponent(photo.storageName)
        let data = await Task.detached(priority: .userInitiated) {
            try? Data(contentsOf: url, options: [.mappedIfSafe])
        }.value
        guard let data, let image = NSImage(data: data) else { return nil }
        previewCache.setObject(image, forKey: photo.id.uuidString as NSString)
        return image
    }

    func originalURL(for photo: Photo) -> URL {
        paths.originalsURL.appendingPathComponent(photo.storageName)
    }

    func motionURL(for photo: Photo) -> URL? {
        guard let name = photo.motionStorageName else { return nil }
        return paths.originalsURL.appendingPathComponent(name)
    }

    func formattedSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    func formattedDuration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "0:00" }
        let totalSeconds = Int(seconds.rounded())
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private func scheduleDuplicateMonitorIfNeeded() {
        guard duplicateMonitorTask == nil else { return }
        scheduleNextDuplicateScan(after: duplicateScanInitialDelayNanoseconds)
    }

    private func scheduleNextDuplicateScan(after delayNanoseconds: UInt64) {
        duplicateMonitorTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            await self.performDuplicateScan(showCompletionAlert: false)
            guard !Task.isCancelled else { return }
            self.scheduleNextDuplicateScan(after: self.duplicateScanIntervalNanoseconds)
        }
    }

    private func performDuplicateScan(showCompletionAlert: Bool) async {
        guard !isDuplicateScanning, let service else { return }
        if !showCompletionAlert && (isImporting || isExporting) {
            return
        }
        isDuplicateScanning = true
        defer { isDuplicateScanning = false }

        do {
            let result = try await service.scanDuplicates()
            try Task.checkCancellation()
            if result.backfilledHashCount > 0 {
                let refreshed = try await service.snapshot()
                mergeSnapshotPreservingPendingStories(refreshed)
            }
            applyDuplicateScanResult(result)
            lastDuplicateScanAt = result.completedAt
            if showCompletionAlert {
                alert = duplicateScanAlert(for: result)
            }
        } catch is CancellationError {
            return
        } catch {
            logger.error(
                "[error] duplicate scan failed reason=\(error.localizedDescription, privacy: .public)"
            )
            if showCompletionAlert {
                showError(error, title: "查重失败")
            }
        }
    }

    private func mergeSnapshotPreservingPendingStories(_ refreshed: LibrarySnapshot) {
        var merged = refreshed
        let existingPhotosByID = Dictionary(
            uniqueKeysWithValues: snapshot.photos.map { ($0.id, $0) }
        )
        for index in merged.photos.indices {
            let photoID = merged.photos[index].id
            if let pendingStory = pendingStories[photoID] {
                merged.photos[index].story = pendingStory
            } else if let existingPhoto = existingPhotosByID[photoID] {
                merged.photos[index].story = existingPhoto.story
            }
        }
        snapshot = merged
    }

    private func applyDuplicateScanResult(_ result: DuplicateScanResult) {
        let existingIDs = Set(activePhotos.map(\.id))
        duplicateGroups = result.groups.compactMap { group in
            let photoIDs = group.photoIDs.filter { existingIDs.contains($0) }
            guard photoIDs.count > 1 else { return nil }
            return DuplicateGroup(contentHash: group.contentHash, photoIDs: photoIDs)
        }
        duplicatePhotoIDs = Set(duplicateGroups.flatMap(\.photoIDs))
        if duplicatePhotoIDs.isEmpty && filter == .duplicates {
            filter = .all
        }
    }

    private func refreshDuplicateMatchesFromSnapshot() {
        var photosByHash: [String: [UUID]] = [:]
        for photo in activePhotos {
            guard let contentHash = photo.contentHash else { continue }
            photosByHash[contentHash, default: []].append(photo.id)
        }
        duplicateGroups = photosByHash
            .filter { $0.value.count > 1 }
            .map { DuplicateGroup(contentHash: $0.key, photoIDs: $0.value) }
            .sorted { $0.contentHash < $1.contentHash }
        duplicatePhotoIDs = Set(duplicateGroups.flatMap(\.photoIDs))
        if duplicatePhotoIDs.isEmpty && filter == .duplicates {
            filter = .all
        }
    }

    private func rebuildSnapshotCaches() {
        var active: [Photo] = []
        var trashed: [Photo] = []
        var classified = 0
        var trashBytes: Int64 = 0
        var totalBytes: Int64 = 0
        active.reserveCapacity(snapshot.photos.count)
        trashed.reserveCapacity(snapshot.photos.count / 4)
        for photo in snapshot.photos {
            totalBytes += photo.fileSize
            if photo.isTrashed {
                trashed.append(photo)
                trashBytes += photo.fileSize
            } else {
                active.append(photo)
                if photo.folderID != nil {
                    classified += 1
                }
            }
        }
        cachedActivePhotos = active
        cachedTrashedPhotos = trashed
        cachedClassifiedCount = classified
        cachedTrashTotalBytes = trashBytes
        cachedTotalOriginalBytes = totalBytes
    }

    private func duplicateScanAlert(for result: DuplicateScanResult) -> AppAlert {
        var lines: [String]
        let title: String
        if duplicateGroups.isEmpty {
            title = "查重完成"
            lines = ["未发现内容完全相同的重复媒体。"]
        } else {
            title = "发现重复媒体"
            lines = [
                "发现 \(duplicateGroups.count) 组重复媒体，共 \(duplicatePhotoIDs.count) 项。",
                "已在卡片上标记“重复”，可点击筛选栏“重复”查看。不会自动删除任何媒体。"
            ]
        }
        if result.backfilledHashCount > 0 {
            lines.append("本次为 \(result.backfilledHashCount) 项旧媒体补算了内容摘要。")
        }
        if result.unreadablePhotoCount > 0 {
            lines.append("另有 \(result.unreadablePhotoCount) 项原件无法读取，未参与检查。")
        }
        return AppAlert(title: title, message: lines.joined(separator: "\n"))
    }

    private func importPhotos(from urls: [URL]) async {
        guard let service, !isImporting else { return }
        await flushPendingStory()
        isImporting = true
        importProgress = ImportProgress(
            completed: 0,
            total: urls.count,
            currentFileName: urls[0].lastPathComponent
        )
        let result = await service.importPhotos(from: urls) { [weak self] progress in
            Task { @MainActor in
                self?.importProgress = progress
            }
        }
        let wasCancelled = Task.isCancelled
        do {
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
        } catch {
            showError(error, title: "无法刷新照片库")
        }
        isImporting = false
        importProgress = nil
        importTask = nil

        if wasCancelled {
            alert = AppAlert(
                title: "已取消导入",
                message: "取消前已成功导入 \(result.imported.count) 项媒体，跳过重复 \(result.skippedCount) 项。"
            )
            return
        }

        if result.imported.isEmpty && result.failures.isEmpty {
            if result.skippedCount > 0 {
                alert = AppAlert(
                    title: "没有新增媒体",
                    message: "发现 \(result.skippedCount) 个内容完全相同的重复项目，已全部跳过。"
                )
            } else {
                alert = AppAlert(
                    title: "没有可导入的媒体",
                    message: "所选文件夹中没有找到支持的照片、视频或 Live Photo。"
                )
            }
            return
        }

        if result.failures.isEmpty {
            alert = AppAlert(
                title: "导入完成",
                message: result.skippedCount > 0
                    ? "新增 \(result.imported.count) 项，跳过 \(result.skippedCount) 个重复项目。"
                    : "已导入 \(result.imported.count) 项媒体，均显示在“所有媒体”中。"
            )
        } else {
            let details = result.failures.prefix(5)
                .map { "• \($0.fileName)：\($0.message)" }
                .joined(separator: "\n")
            let remaining = max(0, result.failures.count - 5)
            alert = AppAlert(
                title: "部分媒体未导入",
                message: "新增 \(result.imported.count) 项，跳过重复 \(result.skippedCount) 项，失败 \(result.failures.count) 项。\n\(details)\(remaining > 0 ? "\n另有 \(remaining) 项失败。" : "")"
            )
        }
    }

    private func importFromApplePhotos() async {
        guard let service, !isImporting else { return }
        await flushPendingStory()
        isImporting = true
        importProgress = ImportProgress(
            completed: 0,
            total: 0,
            currentFileName: "正在请求 Apple 照片图库访问权限…"
        )

        do {
            let result = try await service.importFromApplePhotos { [weak self] progress in
                Task { @MainActor in
                    self?.importProgress = progress
                }
            }
            let wasCancelled = Task.isCancelled
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
            isImporting = false
            importProgress = nil
            importTask = nil

            if wasCancelled {
                alert = AppAlert(
                    title: "已取消从 Apple 照片导入",
                    message: "取消前已新增 \(result.imported.count) 项，跳过重复或此前导入 \(result.skippedCount) 项。\(limitedAccessNotice(result))",
                    opensPhotoSettings: result.limitedPhotoAccess
                )
                return
            }

            if result.failures.isEmpty {
                alert = AppAlert(
                    title: "Apple 照片导入完成",
                    message: (result.imported.isEmpty
                        ? "没有新增项目；已跳过 \(result.skippedCount) 项重复或此前导入过的内容。"
                        : "新增 \(result.imported.count) 项，跳过重复或此前导入 \(result.skippedCount) 项。")
                        + limitedAccessNotice(result),
                    opensPhotoSettings: result.limitedPhotoAccess
                )
            } else {
                let details = result.failures.prefix(5)
                    .map { "• \($0.fileName)：\($0.message)" }
                    .joined(separator: "\n")
                let remaining = max(0, result.failures.count - 5)
                alert = AppAlert(
                    title: "部分 Apple 照片未导入",
                    message: "新增 \(result.imported.count) 项，跳过重复或此前导入 \(result.skippedCount) 项，失败 \(result.failures.count) 项。\n\(details)\(remaining > 0 ? "\n另有 \(remaining) 项失败。" : "")\(limitedAccessNotice(result))",
                    opensPhotoSettings: result.limitedPhotoAccess
                )
            }
        } catch {
            isImporting = false
            importProgress = nil
            importTask = nil
            showError(error, title: "无法从 Apple 照片导入")
        }
    }

    private func export(mode: ExportMode, to destination: URL) async {
        guard let service, !isExporting else { return }
        await flushPendingStory()
        isExporting = true
        do {
            let result = try await service.export(mode: mode, to: destination)
            snapshot = try await service.snapshot()
            refreshDuplicateMatchesFromSnapshot()
            isExporting = false
            exportTask = nil
            alert = AppAlert(
                title: "导出完成",
                message: mode == .all
                    ? "已将 \(result.photoCount) 项媒体平铺导出到：\n\(result.archiveURL.path)"
                    : "已导出 \(result.folderCount) 个分类文件夹、\(result.photoCount) 项媒体到：\n\(result.archiveURL.path)"
            )
        } catch is CancellationError {
            isExporting = false
            exportTask = nil
            alert = AppAlert(
                title: "已取消导出",
                message: "未完成的临时压缩包已清理。"
            )
        } catch {
            isExporting = false
            exportTask = nil
            showError(error, title: "导出失败")
        }
    }

    private func persistStory(photoID: UUID) async -> Bool {
        guard let story = pendingStories[photoID] else { return true }
        guard let service else { return false }
        do {
            try await service.updateStory(photoID: photoID, story: story)
            if pendingStories[photoID] == story {
                pendingStories.removeValue(forKey: photoID)
            }
            failedStoryIDs.remove(photoID)
            if selectedPhotoIDs == [photoID] {
                storySaveState = pendingStories[photoID] == nil ? .saved : .saving
            }
            return true
        } catch {
            failedStoryIDs.insert(photoID)
            if selectedPhotoIDs == [photoID] {
                storySaveState = .failed
            }
            showError(error, title: "故事保存失败")
            return false
        }
    }

    private func syncStoryDraftFromSelection() {
        if let photo = singleSelectedPhoto {
            storyDraft = photo.story
            if failedStoryIDs.contains(photo.id) {
                storySaveState = .failed
            } else if pendingStories[photo.id] != nil {
                storySaveState = .saving
            } else {
                storySaveState = .saved
            }
        } else {
            storyDraft = ""
            storySaveState = .saved
        }
    }

    private func pruneExpandedFolders() {
        let parentIDs = Set(snapshot.folders.compactMap(\.parentID))
        expandedFolderIDs.formIntersection(parentIDs)
    }

    private func showError(_ error: Error, title: String) {
        alert = AppAlert(
            title: title,
            message: (error as? LocalizedError)?.errorDescription
                ?? "操作未完成，请稍后重试。"
        )
    }

    private func limitedAccessNotice(_ result: ImportResult) -> String {
        guard result.limitedPhotoAccess else { return "" }
        return "\n\n当前仅获得部分照片访问权限，只处理了已授权项目。可在“系统设置 → 隐私与安全性 → 照片”中调整访问范围。"
    }
}

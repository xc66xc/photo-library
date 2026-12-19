import AppKit
import Foundation
import PhotoLibraryCore
import SwiftUI
import UniformTypeIdentifiers

enum PhotoFilter: String, CaseIterable, Identifiable {
    case all
    case classified
    case unclassified

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .classified: return "已分类"
        case .unclassified: return "未分类"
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
}

struct DeletePhotosRequest: Identifiable {
    let id = UUID()
    let photoIDs: [UUID]
}

struct ExportSheetRequest: Identifiable {
    let id = UUID()
    let mode: ExportMode
}

@MainActor
final class PhotoLibraryViewModel: ObservableObject {
    @Published private(set) var snapshot = LibrarySnapshot.empty
    @Published private(set) var isBootstrapping = true
    @Published private(set) var isImporting = false
    @Published private(set) var isExporting = false
    @Published private(set) var importProgress: ImportProgress?
    @Published private(set) var storySaveState: StorySaveState = .saved
    @Published var selectedPhotoIDs = Set<UUID>()
    @Published var isMultiSelecting = false
    @Published var activeFolderID: UUID?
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
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private let previewCache = NSCache<NSString, NSImage>()
    private var selectionAnchorID: UUID?
    private var pendingStories: [UUID: String] = [:]
    private var failedStoryIDs = Set<UUID>()
    private var storySaveTasks: [UUID: Task<Void, Never>] = [:]
    private var importTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?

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

    var totalPhotoCount: Int { snapshot.photos.count }
    var classifiedCount: Int { snapshot.photos.filter { $0.folderID != nil }.count }
    var unclassifiedCount: Int { totalPhotoCount - classifiedCount }
    var totalOriginalBytes: Int64 { snapshot.photos.reduce(0) { $0 + $1.fileSize } }

    var visiblePhotos: [Photo] {
        var result = snapshot.photos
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

    var isInspectorVisible: Bool { isMultiSelecting || !selectedPhotoIDs.isEmpty }

    var activeFolder: PhotoFolder? {
        guard let activeFolderID else { return nil }
        return snapshot.folders.first { $0.id == activeFolderID }
    }

    var currentTitle: String { activeFolder?.name ?? "所有媒体" }

    var currentTitleDetail: String? {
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
        do {
            snapshot = try await service.bootstrap()
            let parentIDs = Set(snapshot.folders.compactMap(\.parentID))
            expandedFolderIDs = Set(
                snapshot.folders
                    .filter { $0.parentID == nil && parentIDs.contains($0.id) }
                    .map(\.id)
            )
        } catch {
            showError(error, title: "无法载入照片库")
        }
        isBootstrapping = false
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
            guard let folderID = photo.folderID else { return false }
            return ids.contains(folderID)
        }.count
    }

    func numberOfDirectChildFolders(of folder: PhotoFolder) -> Int {
        snapshot.folders.filter { $0.parentID == folder.id }.count
    }

    func selectFolder(_ id: UUID?) {
        isMultiSelecting = false
        activeFolderID = id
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
            await self?.persistStory(photoID: photo.id)
        }
    }

    func flushPendingStory() async {
        let photoIDs = Array(pendingStories.keys)
        for id in photoIDs {
            storySaveTasks[id]?.cancel()
            storySaveTasks.removeValue(forKey: id)
        }
        for id in photoIDs {
            await persistStory(photoID: id)
        }
    }

    func retryStorySave() {
        guard let photo = singleSelectedPhoto else { return }
        if pendingStories[photo.id] == nil {
            pendingStories[photo.id] = storyDraft
        }
        failedStoryIDs.remove(photo.id)
        storySaveState = .saving
        Task { [weak self] in
            await self?.persistStory(photoID: photo.id)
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
            pruneExpandedFolders()
            folderEditorRequest = nil
            return true
        } catch {
            showError(error, title: "无法保存文件夹")
            return false
        }
    }

    func presentDeleteFolder(_ folder: PhotoFolder) {
        let childCount = snapshot.descendantFolderIDs(of: folder.id).count
        deleteFolderRequest = DeleteFolderRequest(
            folder: folder,
            childFolderCount: childCount,
            photoCount: photoCount(in: folder)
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
            pruneExpandedFolders()
            selectedPhotoIDs = selectedPhotoIDs.filter { id in
                snapshot.photos.contains { $0.id == id }
            }
            deleteFolderRequest = nil
            alert = AppAlert(
                title: "文件夹已删除",
                message: "已删除 \(result.removedFolderCount) 个文件夹，\(result.unclassifiedPhotoCount) 项媒体已回到“未分类”。"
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
            if isMultiSelecting {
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
        } catch {
            showError(error, title: "无法移出分类")
        }
    }

    func presentDeletePhotos(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        deletePhotosRequest = DeletePhotosRequest(photoIDs: ids)
    }

    func confirmDeletePhotos(_ request: DeletePhotosRequest) async {
        guard let service else { return }
        await flushPendingStory()
        do {
            try await service.deletePhotos(ids: request.photoIDs)
            for id in request.photoIDs {
                storySaveTasks[id]?.cancel()
                storySaveTasks.removeValue(forKey: id)
                pendingStories.removeValue(forKey: id)
                failedStoryIDs.remove(id)
            }
            snapshot = try await service.snapshot()
            selectedPhotoIDs.subtract(request.photoIDs)
            selectionAnchorID = selectedPhotoIDs.first
            deletePhotosRequest = nil
            syncStoryDraftFromSelection()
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

    private func persistStory(photoID: UUID) async {
        guard let story = pendingStories[photoID], let service else { return }
        do {
            try await service.updateStory(photoID: photoID, story: story)
            if pendingStories[photoID] == story {
                pendingStories.removeValue(forKey: photoID)
            }
            failedStoryIDs.remove(photoID)
            if selectedPhotoIDs == [photoID] {
                storySaveState = pendingStories[photoID] == nil ? .saved : .saving
            }
        } catch {
            failedStoryIDs.insert(photoID)
            if selectedPhotoIDs == [photoID] {
                storySaveState = .failed
            }
            showError(error, title: "故事保存失败")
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

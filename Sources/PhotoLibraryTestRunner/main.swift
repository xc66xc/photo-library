import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers
import PhotoLibraryCore

private struct TestFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(message)
    }
}

private struct Harness {
    let root: URL
    let sources: URL
    let exports: URL
    let paths: PhotoLibraryPaths
    let service: PhotoLibraryService
}

private func makeHarness() async throws -> Harness {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("PhotoLibraryTests-\(UUID().uuidString)", isDirectory: true)
    let sources = root.appendingPathComponent("sources", isDirectory: true)
    let exports = root.appendingPathComponent("exports", isDirectory: true)
    let library = root.appendingPathComponent("library", isDirectory: true)
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
    let service = try PhotoLibraryService(rootURL: library)
    _ = try await service.bootstrap()
    return Harness(
        root: root,
        sources: sources,
        exports: exports,
        paths: PhotoLibraryPaths(rootURL: library),
        service: service
    )
}

private func makeJPEG(
    named name: String,
    color: (CGFloat, CGFloat, CGFloat),
    in directory: URL
) throws -> URL {
    let width = 32
    let height = 24
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        throw TestFailure("无法创建测试图片上下文")
    }
    context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else {
        throw TestFailure("无法生成测试图片")
    }
    let url = directory.appendingPathComponent(name)
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.jpeg.identifier as CFString,
        1,
        nil
    ) else {
        throw TestFailure("无法创建 JPEG 输出")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw TestFailure("无法写入 JPEG")
    }
    return url
}

private func makeMOV(
    named name: String,
    in directory: URL,
    frameCount: Int = 12
) throws -> URL {
    let url = directory.appendingPathComponent(name)
    if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
    }
    let width = 64
    let height = 48
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
    )
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
    )
    guard writer.canAdd(input) else {
        throw TestFailure("无法添加测试视频轨")
    }
    writer.add(input)
    guard writer.startWriting() else {
        throw TestFailure("无法启动测试视频写入：\(String(describing: writer.error))")
    }
    writer.startSession(atSourceTime: .zero)

    for frame in 0..<frameCount {
        while !input.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.005)
        }
        var pixelBuffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32ARGB,
            nil,
            &pixelBuffer
        )
        guard result == kCVReturnSuccess, let pixelBuffer else {
            throw TestFailure("无法创建测试视频帧")
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytes = CVPixelBufferGetBytesPerRow(pixelBuffer) * height
            memset(base, Int32(40 + frame * 10), bytes)
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        let time = CMTime(value: Int64(frame), timescale: 24)
        guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
            throw TestFailure("无法追加测试视频帧：\(String(describing: writer.error))")
        }
    }
    input.markAsFinished()
    let semaphore = DispatchSemaphore(value: 0)
    writer.finishWriting {
        semaphore.signal()
    }
    semaphore.wait()
    guard writer.status == .completed else {
        throw TestFailure("测试视频写入失败：\(String(describing: writer.error))")
    }
    return url
}

private func unzipEntries(_ archiveURL: URL) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    process.arguments = ["-t", archiveURL.path]
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw TestFailure("unzip 完整性校验失败：\(archiveURL.lastPathComponent)")
    }

    let data = try Data(contentsOf: archiveURL)
    guard let endOffset = findEndOfCentralDirectory(in: data) else {
        throw TestFailure("ZIP 缺少中央目录结束记录")
    }
    let count = Int(readUInt16(data, at: endOffset + 10))
    let centralOffset = Int(readUInt32(data, at: endOffset + 16))
    var cursor = centralOffset
    var names: [String] = []
    for _ in 0..<count {
        guard cursor + 46 <= data.count,
              readUInt32(data, at: cursor) == 0x0201_4B50 else {
            throw TestFailure("ZIP 中央目录记录损坏")
        }
        let flags = readUInt16(data, at: cursor + 8)
        guard flags & 0x0800 != 0 else {
            throw TestFailure("ZIP 文件名未标记 UTF-8")
        }
        let nameLength = Int(readUInt16(data, at: cursor + 28))
        let extraLength = Int(readUInt16(data, at: cursor + 30))
        let commentLength = Int(readUInt16(data, at: cursor + 32))
        let nameStart = cursor + 46
        let nameEnd = nameStart + nameLength
        guard nameEnd <= data.count,
              let name = String(data: data[nameStart..<nameEnd], encoding: .utf8) else {
            throw TestFailure("ZIP 文件名不是合法 UTF-8")
        }
        names.append(name)
        cursor = nameEnd + extraLength + commentLength
    }
    return names
}

private func sqliteOutput(databasePath: String, sql: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = [databasePath, sql]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw TestFailure("sqlite3 校验失败")
    }
    return String(
        decoding: output.fileHandleForReading.readDataToEndOfFile(),
        as: UTF8.self
    )
}

private func findEndOfCentralDirectory(in data: Data) -> Int? {
    guard data.count >= 22 else { return nil }
    for offset in stride(from: data.count - 22, through: 0, by: -1)
    where readUInt32(data, at: offset) == 0x0605_4B50 {
        return offset
    }
    return nil
}

private func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

private func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
    UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
}

private func testImportMoveStoryAndClassificationPath() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let first = try makeJPEG(named: "第一张.jpg", color: (0.9, 0.2, 0.2), in: harness.sources)
    let second = try makeJPEG(named: "第二张.jpg", color: (0.2, 0.7, 0.4), in: harness.sources)

    let importResult = await harness.service.importPhotos(from: [first, second])
    try expect(importResult.imported.count == 2, "应导入 2 张照片")
    try expect(importResult.failures.isEmpty, "正常图片不应导入失败")

    let root = try await harness.service.createFolder(name: "旅行", parentID: nil)
    let child = try await harness.service.createFolder(name: "2026", parentID: root.id)
    let leaf = try await harness.service.createFolder(name: "杭州", parentID: child.id)

    let imported = importResult.imported
    try await harness.service.movePhotos(ids: [imported[0].id], to: leaf.id)
    try await harness.service.updateStory(photoID: imported[0].id, story: "那天早上湖面很安静。")

    let snapshot = try await harness.service.snapshot()
    try expect(snapshot.folderPath(for: leaf.id) == "旅行 / 2026 / 杭州", "分类路径应完整")
    try expect(
        snapshot.photos.first(where: { $0.id == imported[0].id })?.folderID == leaf.id,
        "照片应位于三级文件夹"
    )
    try expect(
        snapshot.photos.first(where: { $0.id == imported[0].id })?.story == "那天早上湖面很安静。",
        "故事应持久化"
    )
    try expect(
        snapshot.photos.first(where: { $0.id == imported[1].id })?.folderID == nil,
        "未移动的照片应保持未分类"
    )
}

private func testDeletingFolderSubtreeReturnsPhotosToUnclassified() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let source = try makeJPEG(named: "照片.jpg", color: (0.3, 0.4, 0.8), in: harness.sources)
    let imported = await harness.service.importPhotos(from: [source]).imported
    let parent = try await harness.service.createFolder(name: "家庭", parentID: nil)
    let child = try await harness.service.createFolder(name: "周末", parentID: parent.id)
    try await harness.service.movePhotos(ids: [imported[0].id], to: child.id)

    let deletion = try await harness.service.deleteFolder(id: parent.id)
    try expect(deletion.removedFolderCount == 2, "应删除父子两个文件夹")
    try expect(deletion.unclassifiedPhotoCount == 1, "应报告 1 张照片回到未分类")

    let snapshot = try await harness.service.snapshot()
    try expect(snapshot.folders.isEmpty, "文件夹子树应清空")
    try expect(snapshot.photos.count == 1, "照片不能随文件夹删除")
    try expect(snapshot.photos[0].folderID == nil, "照片应回到未分类")
}

private func testExportAllFlattensWhileCategoryExportPreservesFolders() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let firstDirectory = harness.sources.appendingPathComponent("A", isDirectory: true)
    let secondDirectory = harness.sources.appendingPathComponent("B", isDirectory: true)
    try FileManager.default.createDirectory(at: firstDirectory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
    let first = try makeJPEG(named: "同一张.jpg", color: (0.8, 0.3, 0.1), in: firstDirectory)
    let second = try makeJPEG(named: "同一张.jpg", color: (0.1, 0.5, 0.8), in: secondDirectory)
    let unclassified = try makeJPEG(named: "未分类.jpg", color: (0.5, 0.5, 0.5), in: harness.sources)
    let imported = await harness.service.importPhotos(from: [first, second, unclassified]).imported

    let travel = try await harness.service.createFolder(name: "旅行", parentID: nil)
    let year = try await harness.service.createFolder(name: "2026", parentID: travel.id)
    let hangzhou = try await harness.service.createFolder(name: "杭州", parentID: year.id)
    _ = try await harness.service.createFolder(name: "空目录", parentID: nil)
    try await harness.service.movePhotos(ids: [imported[0].id], to: hangzhou.id)
    try await harness.service.movePhotos(ids: [imported[1].id], to: travel.id)

    let allZip = harness.exports.appendingPathComponent("all.zip")
    let allResult = try await harness.service.export(mode: .all, to: allZip)
    try expect(allResult.photoCount == 3, "全量导出应包含全部 3 张照片")
    let allEntries = try unzipEntries(allZip)
    try expect(
        allEntries.contains("同一张.jpg"),
        "全量导出应包含第一张同名照片，实际条目：\(allEntries)"
    )
    try expect(allEntries.contains("同一张 (2).jpg"), "全量导出应自动处理重名")
    try expect(allEntries.contains("未分类.jpg"), "全量导出应包含未分类照片")
    try expect(!allEntries.contains(where: { $0.contains("/") }), "全量导出必须平铺")

    let categoryZip = harness.exports.appendingPathComponent("categories.zip")
    let categoryResult = try await harness.service.export(mode: .categories, to: categoryZip)
    try expect(categoryResult.photoCount == 2, "分类导出应排除未分类照片")
    let categoryEntries = try unzipEntries(categoryZip)
    try expect(categoryEntries.contains("旅行/"), "应包含一级文件夹")
    try expect(categoryEntries.contains("旅行/2026/"), "应包含二级文件夹")
    try expect(categoryEntries.contains("旅行/2026/杭州/"), "应包含三级文件夹")
    try expect(categoryEntries.contains("空目录/"), "应保留空文件夹")
    try expect(
        categoryEntries.contains("旅行/2026/杭州/同一张.jpg"),
        "分类导出应保留嵌套目录与照片"
    )
    try expect(categoryEntries.contains("旅行/同一张.jpg"), "应保留父文件夹直接照片")
    try expect(!categoryEntries.contains("未分类.jpg"), "分类导出不应包含未分类照片")
}

private func testCategoryExportWithoutFoldersFailsAndDeletePhotoRemovesFiles() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let source = try makeJPEG(named: "单独.jpg", color: (0.2, 0.6, 0.8), in: harness.sources)
    let imported = await harness.service.importPhotos(from: [source]).imported
    let originalURL = harness.paths.originalsURL.appendingPathComponent(imported[0].storageName)
    let thumbnailURL = harness.paths.thumbnailsURL.appendingPathComponent(imported[0].thumbnailName)
    try expect(FileManager.default.fileExists(atPath: originalURL.path), "原件应复制进照片库")
    try expect(FileManager.default.fileExists(atPath: thumbnailURL.path), "缩略图应生成")

    var didThrowNoFolders = false
    do {
        _ = try await harness.service.export(
            mode: .categories,
            to: harness.exports.appendingPathComponent("empty.zip")
        )
    } catch PhotoLibraryError.noFolders {
        didThrowNoFolders = true
    }
    try expect(didThrowNoFolders, "无文件夹时分类导出应失败并提示先建立分类")

    try await harness.service.trashPhotos(ids: [imported[0].id])
    try expect(FileManager.default.fileExists(atPath: originalURL.path), "移到废纸篓不应删除原件")
    try expect(FileManager.default.fileExists(atPath: thumbnailURL.path), "移到废纸篓不应删除缩略图")
    try await harness.service.deletePhotos(ids: [imported[0].id])
    try expect(!FileManager.default.fileExists(atPath: originalURL.path), "永久删除应移除原件")
    try expect(!FileManager.default.fileExists(atPath: thumbnailURL.path), "永久删除应移除缩略图")
    let snapshot = try await harness.service.snapshot()
    try expect(snapshot.photos.isEmpty, "删除照片后数据库应为空")
}

private func testDuplicateSiblingFolderNameIsRejected() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    _ = try await harness.service.createFolder(name: "旅行", parentID: nil)

    var didRejectDuplicate = false
    do {
        _ = try await harness.service.createFolder(name: "旅行", parentID: nil)
    } catch PhotoLibraryError.duplicateFolderName {
        didRejectDuplicate = true
    }
    try expect(didRejectDuplicate, "同级同名文件夹应被拒绝")
}

private func testMissingDatabaseNeverDeletesExistingOriginals() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("PhotoLibrarySafetyTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = PhotoLibraryPaths(rootURL: root)
    try paths.prepare()
    let original = paths.originalsURL.appendingPathComponent("must-survive.jpg")
    try Data([0x01, 0x02, 0x03]).write(to: original)

    let service = try PhotoLibraryService(rootURL: root)
    let snapshot = try await service.bootstrap()
    try expect(snapshot.photos.isEmpty, "缺失数据库时应建立空快照")
    try expect(
        FileManager.default.fileExists(atPath: original.path),
        "数据库缺失或重建时绝不能自动删除 originals 中的原图"
    )
}

private func testBackslashFolderNameIsRejected() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    var didReject = false
    do {
        _ = try await harness.service.createFolder(name: "..\\payload", parentID: nil)
    } catch PhotoLibraryError.invalidFolderName {
        didReject = true
    }
    try expect(didReject, "含反斜杠的文件夹名应被拒绝，避免 ZIP 路径穿越")
}

private func testVideoAndLivePhotoImportExportAndDelete() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let still = try makeJPEG(named: "IMG_1001.jpg", color: (0.7, 0.4, 0.2), in: harness.sources)
    let motion = try makeMOV(named: "IMG_1001.mov", in: harness.sources)
    let clip = try makeMOV(named: "clip.mov", in: harness.sources)

    let result = await harness.service.importPhotos(from: [still, motion, clip])
    try expect(result.failures.isEmpty, "视频与 Live Photo 不应导入失败：\(result.failures)")
    try expect(result.imported.count == 2, "同名照片与 MOV 应合并为一个 Live Photo 项目")

    let livePhoto = try result.imported.first(where: { $0.mediaKind == .livePhoto }).unwrap(
        "应导入 Live Photo"
    )
    let video = try result.imported.first(where: { $0.mediaKind == .video }).unwrap(
        "应导入普通 MOV 视频"
    )
    try expect(livePhoto.motionStorageName != nil, "Live Photo 应保存配对视频路径")
    try expect(livePhoto.motionOriginalName == "IMG_1001.mov", "Live Photo 应保存配对视频原名")
    try expect((livePhoto.duration ?? 0) > 0, "Live Photo 应保存视频时长")
    try expect((video.duration ?? 0) > 0, "普通视频应保存时长")
    try expect(
        FileManager.default.fileExists(
            atPath: harness.paths.originalsURL
                .appendingPathComponent(livePhoto.motionStorageName!).path
        ),
        "Live Photo 的配对 MOV 应复制进照片库"
    )

    let folder = try await harness.service.createFolder(name: "实况", parentID: nil)
    try await harness.service.movePhotos(ids: [livePhoto.id], to: folder.id)

    let allZip = harness.exports.appendingPathComponent("media-all.zip")
    let allResult = try await harness.service.export(mode: .all, to: allZip)
    try expect(allResult.photoCount == 2, "Live Photo 应计为一个导出的媒体项目")
    let allEntries = try unzipEntries(allZip)
    try expect(allEntries.contains("IMG_1001.jpg"), "全量导出应包含 Live Photo 照片")
    try expect(allEntries.contains("IMG_1001.mov"), "全量导出应包含 Live Photo 配对 MOV")
    try expect(allEntries.contains("clip.mov"), "全量导出应包含普通视频")

    let categoryZip = harness.exports.appendingPathComponent("media-categories.zip")
    let categoryResult = try await harness.service.export(mode: .categories, to: categoryZip)
    try expect(categoryResult.photoCount == 1, "分类导出应只包含已分类的 Live Photo")
    let categoryEntries = try unzipEntries(categoryZip)
    try expect(categoryEntries.contains("实况/IMG_1001.jpg"), "分类导出应保留 Live Photo 照片")
    try expect(categoryEntries.contains("实况/IMG_1001.mov"), "分类导出应保留 Live Photo MOV")
    try expect(!categoryEntries.contains("clip.mov"), "分类导出不应包含未分类视频")

    let stillPath = harness.paths.originalsURL.appendingPathComponent(livePhoto.storageName)
    let motionPath = harness.paths.originalsURL.appendingPathComponent(livePhoto.motionStorageName!)
    try await harness.service.trashPhotos(ids: [livePhoto.id])
    try await harness.service.deletePhotos(ids: [livePhoto.id])
    try expect(!FileManager.default.fileExists(atPath: stillPath.path), "删除 Live Photo 应删除照片")
    try expect(!FileManager.default.fileExists(atPath: motionPath.path), "删除 Live Photo 应删除 MOV")
}

private func testVersionOneDatabaseMigratesToMediaSchema() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("PhotoLibraryMigrationTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = PhotoLibraryPaths(rootURL: root)
    try paths.prepare()

    var database: OpaquePointer?
    guard sqlite3_open(paths.databaseURL.path, &database) == SQLITE_OK, let database else {
        throw TestFailure("无法创建旧版测试数据库")
    }
    let schema = """
    PRAGMA foreign_keys = ON;
    CREATE TABLE folders (
        id TEXT PRIMARY KEY NOT NULL,
        parent_id TEXT REFERENCES folders(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE TABLE photos (
        id TEXT PRIMARY KEY NOT NULL,
        folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL,
        original_name TEXT NOT NULL,
        storage_name TEXT NOT NULL,
        thumbnail_name TEXT NOT NULL,
        story TEXT NOT NULL DEFAULT '',
        imported_at REAL NOT NULL,
        captured_at REAL,
        width INTEGER NOT NULL DEFAULT 0,
        height INTEGER NOT NULL DEFAULT 0,
        file_size INTEGER NOT NULL DEFAULT 0
    );
    INSERT INTO photos (
        id, original_name, storage_name, thumbnail_name, story,
        imported_at, width, height, file_size
    ) VALUES (
        '11111111-1111-1111-1111-111111111111', 'legacy.jpg', 'legacy.jpg',
        '11111111-1111-1111-1111-111111111111.jpg', '旧照片',
        1000, 100, 80, 2048
    );
    PRAGMA user_version = 1;
    """
    var errorMessage: UnsafeMutablePointer<CChar>?
    let executionResult = sqlite3_exec(database, schema, nil, nil, &errorMessage)
    if executionResult != SQLITE_OK {
        let message = errorMessage.map { String(cString: $0) } ?? "未知错误"
        sqlite3_free(errorMessage)
        sqlite3_close(database)
        throw TestFailure("旧版数据库初始化失败：\(message)")
    }
    sqlite3_close(database)

    let service = try PhotoLibraryService(rootURL: root)
    let snapshot = try await service.bootstrap()
    try expect(snapshot.photos.count == 1, "迁移后旧照片记录应保留")
    try expect(snapshot.photos[0].mediaKind == .photo, "旧照片应默认迁移为普通照片")
    try expect(snapshot.photos[0].story == "旧照片", "旧照片故事应保留")
    try expect(snapshot.photos[0].motionStorageName == nil, "旧照片不应有配对视频")
    try expect(snapshot.photos[0].sourceIdentifier == nil, "旧照片不应有 Apple 来源标识")
    try expect(snapshot.photos[0].contentHash == nil, "缺失原件的旧记录无法补算摘要")
    let schemaState = try sqliteOutput(
        databasePath: paths.databaseURL.path,
        sql: """
        PRAGMA user_version;
        PRAGMA table_info(photos);
        PRAGMA foreign_key_check;
        PRAGMA integrity_check;
        SELECT name FROM sqlite_master WHERE type='index' AND name IN ('idx_photos_source_identifier','idx_photos_content_hash');
        """
    )
    try expect(schemaState.contains("5"), "数据库应迁移到 schema v5")
    try expect(schemaState.contains("trashed_at"), "数据库应增加废纸篓状态列")
    try expect(schemaState.contains("ok"), "迁移后数据库完整性检查应通过")
    try expect(
        schemaState.contains("idx_photos_source_identifier"),
        "应创建 Apple 来源标识唯一索引"
    )
    try expect(
        schemaState.contains("idx_photos_content_hash"),
        "应创建精确内容摘要索引"
    )
}

private func testRecursiveFolderImportSkipsHiddenAndUnsupportedFiles() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let folder = harness.sources.appendingPathComponent("待导入", isDirectory: true)
    let nested = folder.appendingPathComponent("子目录", isDirectory: true)
    let deep = nested.appendingPathComponent("更深一层", isDirectory: true)
    for directory in [folder, nested, deep] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    _ = try makeJPEG(named: "普通照片.jpg", color: (0.2, 0.5, 0.8), in: folder)
    _ = try makeJPEG(named: "IMG_5000.jpg", color: (0.8, 0.5, 0.2), in: nested)
    _ = try makeMOV(named: "IMG_5000.mov", in: nested)
    _ = try makeMOV(named: "片段.mov", in: deep)
    _ = try makeJPEG(named: ".隐藏照片.jpg", color: (0.3, 0.3, 0.3), in: nested)
    try "说明".write(to: folder.appendingPathComponent("说明.txt"), atomically: true, encoding: .utf8)

    let result = await harness.service.importPhotos(from: [folder])
    try expect(result.failures.isEmpty, "文件夹导入不应因为无关文件而失败：\(result.failures)")
    try expect(result.imported.count == 3, "应递归导入照片、Live Photo 和视频共 3 项")
    try expect(result.imported.filter { $0.mediaKind == .photo }.count == 1, "应导入 1 张普通照片")
    try expect(result.imported.filter { $0.mediaKind == .livePhoto }.count == 1, "应导入 1 个 Live Photo")
    try expect(result.imported.filter { $0.mediaKind == .video }.count == 1, "应导入 1 个视频")
    try expect(
        !result.imported.contains(where: { $0.originalName == ".隐藏照片.jpg" }),
        "隐藏文件不应导入"
    )
}

private func testExactDuplicateContentIsSkipped() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }

    let first = try makeJPEG(named: "原图.jpg", color: (0.4, 0.6, 0.7), in: harness.sources)
    let duplicateDirectory = harness.sources.appendingPathComponent("副本", isDirectory: true)
    try FileManager.default.createDirectory(at: duplicateDirectory, withIntermediateDirectories: true)
    let duplicate = duplicateDirectory.appendingPathComponent("不同文件名.jpg")
    try FileManager.default.copyItem(at: first, to: duplicate)

    let firstImport = await harness.service.importPhotos(from: [first, duplicate])
    try expect(firstImport.imported.count == 1, "相同内容的不同文件名只应导入一项")
    try expect(firstImport.skippedCount == 1, "第二份相同内容应计为跳过")
    try expect(firstImport.imported[0].contentHash != nil, "导入项目应保存内容摘要")

    let repeatedImport = await harness.service.importPhotos(from: [first])
    try expect(repeatedImport.imported.isEmpty, "再次导入相同文件不应新增")
    try expect(repeatedImport.skippedCount == 1, "再次导入应报告一个重复项目")

    let liveDirectoryA = harness.sources.appendingPathComponent("实况A", isDirectory: true)
    let liveDirectoryB = harness.sources.appendingPathComponent("实况B", isDirectory: true)
    for directory in [liveDirectoryA, liveDirectoryB] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let liveStill = try makeJPEG(named: "LIVE.jpg", color: (0.7, 0.3, 0.2), in: liveDirectoryA)
    let liveMotion = try makeMOV(named: "LIVE.mov", in: liveDirectoryA)
    let liveStillCopy = liveDirectoryB.appendingPathComponent("RENAMED.jpg")
    let liveMotionCopy = liveDirectoryB.appendingPathComponent("RENAMED.mov")
    try FileManager.default.copyItem(at: liveStill, to: liveStillCopy)
    try FileManager.default.copyItem(at: liveMotion, to: liveMotionCopy)

    let liveImport = await harness.service.importPhotos(from: [liveStill, liveMotion])
    try expect(liveImport.imported.count == 1, "应导入一个 Live Photo")
    let duplicateLiveImport = await harness.service.importPhotos(from: [liveStillCopy, liveMotionCopy])
    try expect(duplicateLiveImport.imported.isEmpty, "相同照片与 MOV 的 Live Photo 应判定重复")
    try expect(duplicateLiveImport.skippedCount == 1, "重复 Live Photo 应计为跳过")
    let snapshot = try await harness.service.snapshot()
    try expect(snapshot.photos.count == 2, "照片库应保留一项普通照片和一项 Live Photo")
}

private func testExistingLibraryBackfillsContentHashes() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let source = try makeJPEG(named: "补算.jpg", color: (0.3, 0.6, 0.4), in: harness.sources)
    let imported = await harness.service.importPhotos(from: [source]).imported
    let originalHash = try imported[0].contentHash.unwrap("导入时应生成内容摘要")

    _ = try sqliteOutput(
        databasePath: harness.paths.databaseURL.path,
        sql: "UPDATE photos SET content_hash = NULL;"
    )
    let reopened = try PhotoLibraryService(rootURL: harness.paths.rootURL)
    _ = try await reopened.bootstrap()
    let repeated = await reopened.importPhotos(from: [source])
    try expect(repeated.imported.isEmpty, "缺失摘要的旧项目应在导入前补算并参与查重")
    try expect(repeated.skippedCount == 1, "补算后相同内容应被跳过")
    let snapshot = try await reopened.snapshot()
    try expect(snapshot.photos.count == 1, "补算摘要不应改变项目数量")
    try expect(snapshot.photos[0].contentHash == originalHash, "导入流程应补算既有原件的摘要")
}

private func testDuplicateScanFindsExistingDuplicatesAndBackfillsHashes() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let first = try makeJPEG(named: "甲.jpg", color: (0.8, 0.2, 0.2), in: harness.sources)
    let second = try makeJPEG(named: "乙.jpg", color: (0.2, 0.8, 0.2), in: harness.sources)
    let third = try makeJPEG(named: "丙.jpg", color: (0.2, 0.2, 0.8), in: harness.sources)
    let imported = await harness.service.importPhotos(from: [first, second, third]).imported
    try expect(imported.count == 3, "应导入 3 张测试图片")
    let byName = Dictionary(uniqueKeysWithValues: imported.map { ($0.originalName, $0) })
    let firstPhoto = try byName["甲.jpg"].unwrap("缺少甲图片")
    let secondPhoto = try byName["乙.jpg"].unwrap("缺少乙图片")
    let thirdPhoto = try byName["丙.jpg"].unwrap("缺少丙图片")

    _ = try sqliteOutput(
        databasePath: harness.paths.databaseURL.path,
        sql: """
        UPDATE photos
        SET content_hash = (SELECT content_hash FROM photos WHERE id = '\(firstPhoto.id.uuidString)')
        WHERE id = '\(secondPhoto.id.uuidString)';
        UPDATE photos SET content_hash = NULL WHERE id = '\(thirdPhoto.id.uuidString)';
        """
    )

    let reopened = try PhotoLibraryService(rootURL: harness.paths.rootURL)
    _ = try await reopened.bootstrap()
    let firstScan = try await reopened.scanDuplicates()
    try expect(firstScan.groups.count == 1, "后台扫描应识别 1 组重复媒体")
    try expect(
        Set(firstScan.groups[0].photoIDs) == Set([firstPhoto.id, secondPhoto.id]),
        "重复组应包含摘要相同的两张图片"
    )
    try expect(firstScan.checkedPhotoCount == 3, "扫描应检查全部 3 项媒体")
    try expect(firstScan.backfilledHashCount == 1, "扫描应为缺失摘要的旧媒体补算 1 项")
    try expect(firstScan.unreadablePhotoCount == 0, "原件完整时不应记录无法读取")
    let snapshot = try await reopened.snapshot()
    try expect(
        snapshot.photos.allSatisfy { $0.contentHash != nil },
        "扫描后所有可读媒体都应有内容摘要"
    )

    let secondScan = try await reopened.scanDuplicates()
    try expect(secondScan.groups.count == 1, "重复扫描结果应保持幂等")
    try expect(secondScan.backfilledHashCount == 0, "摘要齐全后再次扫描不应重复补算")

    try await reopened.trashPhotos(ids: [secondPhoto.id])
    let trashedScan = try await reopened.scanDuplicates()
    try expect(trashedScan.groups.isEmpty, "废纸篓中的媒体不应参与重复分组")
    try await reopened.restorePhotos(ids: [secondPhoto.id])
    let restoredScan = try await reopened.scanDuplicates()
    try expect(restoredScan.groups.count == 1, "恢复后重复关系应重新出现")

    _ = try sqliteOutput(
        databasePath: harness.paths.databaseURL.path,
        sql: "UPDATE photos SET content_hash = NULL WHERE id = '\(thirdPhoto.id.uuidString)';"
    )
    let thirdOriginal = harness.paths.originalsURL.appendingPathComponent(thirdPhoto.storageName)
    try FileManager.default.removeItem(at: thirdOriginal)
    let thirdScan = try await reopened.scanDuplicates()
    try expect(thirdScan.groups.count == 1, "单项原件缺失不应阻止其他重复组被识别")
    try expect(thirdScan.unreadablePhotoCount == 1, "缺失原件的项目应计入无法读取")
    try expect(thirdScan.backfilledHashCount == 0, "缺失原件不应生成虚假摘要")
}

private func testTrashHidesPreservesRestoresAndSkipsImport() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let folder = try await harness.service.createFolder(name: "旅行", parentID: nil)
    let otherFolder = try await harness.service.createFolder(name: "工作", parentID: nil)
    let firstURL = try makeJPEG(named: "保留故事.jpg", color: (0.7, 0.2, 0.3), in: harness.sources)
    let secondURL = try makeJPEG(named: "正常.jpg", color: (0.2, 0.5, 0.8), in: harness.sources)
    let imported = await harness.service.importPhotos(from: [firstURL, secondURL]).imported
    let byName = Dictionary(uniqueKeysWithValues: imported.map { ($0.originalName, $0) })
    let firstPhoto = try byName["保留故事.jpg"].unwrap("缺少第一张照片")
    let secondPhoto = try byName["正常.jpg"].unwrap("缺少第二张照片")
    try await harness.service.movePhotos(ids: [firstPhoto.id], to: folder.id)
    let originalURL = harness.paths.originalsURL.appendingPathComponent(firstPhoto.storageName)
    let activeDeleteFailures = try await harness.service.deletePhotos(ids: [firstPhoto.id])
    try expect(activeDeleteFailures.isEmpty, "正常媒体不能直接永久删除")
    try expect(FileManager.default.fileExists(atPath: originalURL.path), "拒绝永久删除时不应移除原件")
    let afterRejectedDelete = try await harness.service.snapshot()
    try expect(
        afterRejectedDelete.photos.contains { $0.id == firstPhoto.id && !$0.isTrashed },
        "正常媒体被永久删除拒绝后应保持不动"
    )
    _ = try sqliteOutput(
        databasePath: harness.paths.databaseURL.path,
        sql: "UPDATE photos SET source_identifier = 'apple-asset-1' WHERE id = '\(firstPhoto.id.uuidString)';"
    )
    try await harness.service.updateStory(photoID: firstPhoto.id, story: "湖边的那个早晨。")

    let trashedCount = try await harness.service.trashPhotos(ids: [firstPhoto.id])
    try expect(trashedCount == 1, "移到废纸篓应更新 1 项")
    let trashedSnapshot = try await harness.service.snapshot()
    let trashedPhoto = try trashedSnapshot.photos.first { $0.id == firstPhoto.id }.unwrap("废纸篓记录应保留")
    try expect(trashedPhoto.isTrashed, "媒体应进入废纸篓状态")
    try expect(trashedPhoto.folderID == folder.id, "移到废纸篓应保留原文件夹")
    try expect(trashedPhoto.story == "湖边的那个早晨。", "移到废纸篓应保留故事")
    try expect(trashedPhoto.sourceIdentifier == "apple-asset-1", "移到废纸篓应保留 Apple 来源标识")
    try expect(FileManager.default.fileExists(atPath: originalURL.path), "移到废纸篓应保留原件")
    try await harness.service.movePhotos(ids: [firstPhoto.id], to: otherFolder.id)
    let movedTrashed = try await harness.service.snapshot().photos.first { $0.id == firstPhoto.id }.unwrap(
        "废纸篓记录应保留"
    )
    try expect(movedTrashed.folderID == folder.id, "废纸篓记录不应被普通移动修改分类")
    var rejectedStoryUpdate = false
    do {
        try await harness.service.updateStory(photoID: firstPhoto.id, story: "不应写入")
    } catch {
        rejectedStoryUpdate = true
    }
    try expect(rejectedStoryUpdate, "废纸篓记录不应允许普通故事更新")

    let allZip = harness.exports.appendingPathComponent("trash-all.zip")
    let allResult = try await harness.service.export(mode: .all, to: allZip)
    try expect(allResult.photoCount == 1, "全量导出应排除废纸篓媒体")
    let allEntries = try unzipEntries(allZip)
    try expect(!allEntries.contains("保留故事.jpg"), "废纸篓照片不应进入压缩包")
    try expect(allEntries.contains("正常.jpg"), "正常媒体应继续进入压缩包")

    let reimportWhileTrashed = await harness.service.importPhotos(from: [firstURL])
    try expect(reimportWhileTrashed.imported.isEmpty, "废纸篓期间不应重新导入相同内容")
    try expect(reimportWhileTrashed.skippedCount == 1, "废纸篓内容应被导入查重跳过")

    let restoredCount = try await harness.service.restorePhotos(ids: [firstPhoto.id])
    try expect(restoredCount == 1, "恢复应更新 1 项")
    let restoredSnapshot = try await harness.service.snapshot()
    let restoredPhoto = try restoredSnapshot.photos.first { $0.id == firstPhoto.id }.unwrap("恢复后记录应保留")
    try expect(!restoredPhoto.isTrashed, "恢复后应回到正常状态")
    try expect(restoredPhoto.folderID == folder.id, "恢复后应回到原文件夹")
    try expect(restoredPhoto.story == "湖边的那个早晨。", "恢复后应保留故事")

    _ = try await harness.service.trashPhotos(ids: [firstPhoto.id])
    let folderDeletion = try await harness.service.deleteFolder(id: folder.id)
    try expect(folderDeletion.unclassifiedPhotoCount == 0, "文件夹删除提示不应统计废纸篓项目")
    try expect(folderDeletion.trashedPhotoCount == 1, "文件夹删除应披露受影响的废纸篓项目")
    _ = try await harness.service.restorePhotos(ids: [firstPhoto.id])
    let restoredWithoutFolder = try await harness.service.snapshot().photos.first { $0.id == firstPhoto.id }.unwrap(
        "文件夹删除后仍应保留废纸篓记录"
    )
    try expect(restoredWithoutFolder.folderID == nil, "原文件夹已删除时恢复应进入未分类")
    try expect(restoredWithoutFolder.story == "湖边的那个早晨。", "文件夹删除后恢复仍应保留故事")

    _ = try await harness.service.trashPhotos(ids: [firstPhoto.id])
    try await harness.service.deletePhotos(ids: [firstPhoto.id])
    try expect(!FileManager.default.fileExists(atPath: originalURL.path), "永久删除应移除废纸篓原件")
    let afterDelete = try await harness.service.snapshot()
    try expect(!afterDelete.photos.contains { $0.id == firstPhoto.id }, "永久删除应移除数据库记录")
    try expect(
        afterDelete.photos.contains { $0.id == secondPhoto.id && !$0.isTrashed },
        "永久删除不应影响其他正常媒体"
    )
    let reimportAfterDelete = await harness.service.importPhotos(from: [firstURL])
    try expect(reimportAfterDelete.imported.count == 1, "永久删除后应允许重新导入")
    try expect(reimportAfterDelete.skippedCount == 0, "永久删除后不应继续记住旧指纹")

    let remainingActiveIDs = afterDelete.photos.filter { !$0.isTrashed }.map(\.id)
        + reimportAfterDelete.imported.map(\.id)
    let beforeEmpty = try await harness.service.snapshot()
    let filesBeforeEmpty = beforeEmpty.photos.flatMap { photo -> [URL] in
        var urls = [
            harness.paths.originalsURL.appendingPathComponent(photo.storageName),
            harness.paths.thumbnailsURL.appendingPathComponent(photo.thumbnailName)
        ]
        if let motion = photo.motionStorageName {
            urls.append(harness.paths.originalsURL.appendingPathComponent(motion))
        }
        return urls
    }
    _ = try await harness.service.trashPhotos(ids: remainingActiveIDs)
    let emptyFailures = try await harness.service.emptyTrash()
    try expect(emptyFailures.isEmpty, "清空废纸篓不应遗留清理失败的文件")
    try expect(
        filesBeforeEmpty.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) },
        "清空废纸篓应删除全部本地文件"
    )
    let emptied = try await harness.service.snapshot()
    try expect(emptied.photos.isEmpty, "清空废纸篓应移除全部记录")
}

private func testVersionFourDatabaseMigratesToTrashSchema() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("PhotoLibraryV4Migration-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = PhotoLibraryPaths(rootURL: root)
    try paths.prepare()
    let legacyID = "22222222-2222-2222-2222-222222222222"

    var database: OpaquePointer?
    guard sqlite3_open(paths.databaseURL.path, &database) == SQLITE_OK, let database else {
        throw TestFailure("无法创建 v4 测试数据库")
    }
    let schema = """
    PRAGMA foreign_keys = ON;
    CREATE TABLE folders (
        id TEXT PRIMARY KEY NOT NULL,
        parent_id TEXT REFERENCES folders(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE TABLE photos (
        id TEXT PRIMARY KEY NOT NULL,
        folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL,
        original_name TEXT NOT NULL,
        storage_name TEXT NOT NULL,
        thumbnail_name TEXT NOT NULL,
        story TEXT NOT NULL DEFAULT '',
        imported_at REAL NOT NULL,
        captured_at REAL,
        width INTEGER NOT NULL DEFAULT 0,
        height INTEGER NOT NULL DEFAULT 0,
        file_size INTEGER NOT NULL DEFAULT 0,
        media_kind TEXT NOT NULL DEFAULT 'photo',
        motion_storage_name TEXT,
        motion_original_name TEXT,
        duration REAL,
        source_identifier TEXT,
        content_hash TEXT
    );
    INSERT INTO photos (
        id, original_name, storage_name, thumbnail_name, story,
        imported_at, width, height, file_size, media_kind
    ) VALUES (
        '\(legacyID)', 'v4.jpg', '\(legacyID).jpg', '\(legacyID).jpg',
        'v4 故事', 1000, 100, 80, 2048, 'photo'
    );
    PRAGMA user_version = 4;
    """
    var errorMessage: UnsafeMutablePointer<CChar>?
    let executionResult = sqlite3_exec(database, schema, nil, nil, &errorMessage)
    if executionResult != SQLITE_OK {
        let message = errorMessage.map { String(cString: $0) } ?? "未知错误"
        sqlite3_free(errorMessage)
        sqlite3_close(database)
        throw TestFailure("v4 数据库初始化失败：\(message)")
    }
    sqlite3_close(database)

    let service = try PhotoLibraryService(rootURL: root)
    _ = try await service.bootstrap()
    let reopened = try PhotoLibraryService(rootURL: root)
    let snapshot = try await reopened.bootstrap()
    try expect(snapshot.photos.count == 1, "v4 迁移后旧记录应保留")
    try expect(snapshot.photos[0].trashedAt == nil, "旧记录迁移后应处于正常状态")
    try expect(snapshot.photos[0].story == "v4 故事", "v4 迁移后故事应保留")

    let schemaState = try sqliteOutput(
        databasePath: paths.databaseURL.path,
        sql: """
        PRAGMA user_version;
        PRAGMA table_info(photos);
        PRAGMA foreign_key_check;
        PRAGMA integrity_check;
        """
    )
    try expect(schemaState.contains("5"), "v4 数据库应迁移到 schema v5")
    try expect(schemaState.contains("trashed_at"), "v4 迁移应增加废纸篓列")
    try expect(schemaState.contains("ok"), "v4 迁移应通过完整性检查")

    let legacyIDValue = try UUID(uuidString: legacyID).unwrap("测试 UUID 无效")
    try await reopened.trashPhotos(ids: [legacyIDValue])
    let trashed = try await reopened.snapshot()
    try expect(trashed.photos[0].isTrashed, "迁移后的旧记录应可移入废纸篓")
    try await reopened.restorePhotos(ids: [legacyIDValue])
    let restored = try await reopened.snapshot()
    try expect(!restored.photos[0].isTrashed, "迁移后的旧记录应可恢复")
}

private func testMissingOriginalDoesNotBlockReimport() async throws {
    let harness = try await makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.root) }
    let source = try makeJPEG(named: "可恢复.jpg", color: (0.6, 0.4, 0.7), in: harness.sources)
    let first = await harness.service.importPhotos(from: [source]).imported
    let originalURL = harness.paths.originalsURL.appendingPathComponent(first[0].storageName)
    try FileManager.default.removeItem(at: originalURL)

    let reimport = await harness.service.importPhotos(from: [source])
    try expect(reimport.imported.count == 1, "原件缺失时同一文件应允许重新导入恢复")
    try expect(reimport.skippedCount == 0, "失效摘要不应把可恢复文件当成重复项")
    let snapshot = try await harness.service.snapshot()
    try expect(snapshot.photos.count == 2, "旧缺失记录保留，同时新增一份可读取原件")
}

private extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let self else {
            throw TestFailure(message)
        }
        return self
    }
}

@main
private struct PhotoLibraryTestRunner {
    static func main() async {
        let tests: [(String, () async throws -> Void)] = [
            ("导入、移动、故事与完整分类路径", testImportMoveStoryAndClassificationPath),
            ("删除文件夹子树后照片回未分类", testDeletingFolderSubtreeReturnsPhotosToUnclassified),
            ("全量平铺导出与分类目录导出", testExportAllFlattensWhileCategoryExportPreservesFolders),
            ("无分类导出失败与删除照片清理", testCategoryExportWithoutFoldersFailsAndDeletePhotoRemovesFiles),
            ("同级文件夹重名校验", testDuplicateSiblingFolderNameIsRejected),
            ("数据库缺失时不删除原图", testMissingDatabaseNeverDeletesExistingOriginals),
            ("ZIP 反斜杠路径校验", testBackslashFolderNameIsRejected),
            ("视频与 Live Photo 导入导出删除", testVideoAndLivePhotoImportExportAndDelete),
            ("v1 数据库迁移到媒体模型", testVersionOneDatabaseMigratesToMediaSchema),
            ("v4 数据库迁移到废纸篓结构", testVersionFourDatabaseMigratesToTrashSchema),
            ("递归文件夹导入", testRecursiveFolderImportSkipsHiddenAndUnsupportedFiles),
            ("精确内容重复检查", testExactDuplicateContentIsSkipped),
            ("既有媒体补算内容摘要", testExistingLibraryBackfillsContentHashes),
            ("后台扫描识别重复并补算摘要", testDuplicateScanFindsExistingDuplicatesAndBackfillsHashes),
            ("废纸篓隐藏、恢复与导入跳过", testTrashHidesPreservesRestoresAndSkipsImport),
            ("原件缺失不阻止重新导入", testMissingOriginalDoesNotBlockReimport)
        ]

        var failures = 0
        for (name, test) in tests {
            do {
                try await test()
                print("PASS  \(name)")
            } catch {
                failures += 1
                print("FAIL  \(name): \(error)")
            }
        }

        if failures == 0 {
            print("全部 \(tests.count) 项核心测试通过")
        } else {
            print("\(failures)/\(tests.count) 项核心测试失败")
            exit(1)
        }
    }
}

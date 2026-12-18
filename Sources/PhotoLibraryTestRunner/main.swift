import CoreGraphics
import Foundation
import ImageIO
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

    try await harness.service.deletePhotos(ids: [imported[0].id])
    try expect(!FileManager.default.fileExists(atPath: originalURL.path), "删除照片应移除原件")
    try expect(!FileManager.default.fileExists(atPath: thumbnailURL.path), "删除照片应移除缩略图")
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
            ("ZIP 反斜杠路径校验", testBackslashFolderNameIsRejected)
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

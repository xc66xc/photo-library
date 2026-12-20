import Foundation

enum ZIPExporter {
    private struct Entry {
        let name: String
        let sourceURL: URL?
        let isDirectory: Bool
    }

    static func export(
        mode: ExportMode,
        snapshot: LibrarySnapshot,
        paths: PhotoLibraryPaths,
        destinationURL: URL
    ) throws -> ExportResult {
        let activePhotos = snapshot.photos.filter { !$0.isTrashed }
        switch mode {
        case .all:
            guard !activePhotos.isEmpty else {
                throw PhotoLibraryError.emptyLibrary
            }
        case .categories:
            guard !snapshot.folders.isEmpty else {
                throw PhotoLibraryError.noFolders
            }
        }

        let fileManager = FileManager.default
        let partialURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".photo-library-\(UUID().uuidString).partial.zip")
        defer { try? fileManager.removeItem(at: partialURL) }

        var entries: [Entry] = []
        var exportedPhotoCount = 0

        switch mode {
        case .all:
            var usedNames: [String: Set<String>] = [:]
            for photo in activePhotos.sorted(
                by: { $0.originalName.localizedStandardCompare($1.originalName) == .orderedAscending }
            ) {
                try appendEntries(
                    for: photo,
                    pathPrefix: "",
                    directoryKey: "",
                    paths: paths,
                    entries: &entries,
                    usedNames: &usedNames
                )
                exportedPhotoCount += 1
            }

        case .categories:
            let sortedFolders = snapshot.folders.sorted {
                snapshot.folderPath(for: $0.id)?.localizedStandardCompare(
                    snapshot.folderPath(for: $1.id) ?? ""
                ) == .orderedAscending
            }
            for folder in sortedFolders {
                let path = snapshot.folderPathComponents(for: folder.id)
                    .map(safeComponent)
                    .joined(separator: "/")
                guard !path.isEmpty else { continue }
                entries.append(Entry(name: path + "/", sourceURL: nil, isDirectory: true))
            }

            var usedNames: [String: Set<String>] = [:]
            for photo in activePhotos {
                guard let folderID = photo.folderID else { continue }
                let components = snapshot.folderPathComponents(for: folderID).map(safeComponent)
                guard !components.isEmpty else { continue }
                let directoryKey = components.joined(separator: "/").lowercased()
                let pathPrefix = components.joined(separator: "/") + "/"
                try appendEntries(
                    for: photo,
                    pathPrefix: pathPrefix,
                    directoryKey: directoryKey,
                    paths: paths,
                    entries: &entries,
                    usedNames: &usedNames
                )
                exportedPhotoCount += 1
            }
        }

        guard !entries.isEmpty else {
            throw PhotoLibraryError.exportFailed("没有可写入压缩包的照片或文件夹。")
        }

        let writer = try ZIPStoreWriter(outputURL: partialURL)
        do {
            for entry in entries {
                if Task.isCancelled {
                    throw CancellationError()
                }
                if entry.isDirectory {
                    try writer.addDirectory(name: entry.name)
                } else if let sourceURL = entry.sourceURL {
                    try writer.addFile(name: entry.name, sourceURL: sourceURL)
                }
            }
            try writer.finish()
        } catch let error as PhotoLibraryError {
            throw error
        } catch {
            throw PhotoLibraryError.exportFailed("无法写入 ZIP 压缩包。")
        }

        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: partialURL)
            } else {
                try fileManager.moveItem(at: partialURL, to: destinationURL)
            }
        } catch {
            throw PhotoLibraryError.exportFailed("无法写入所选导出位置。")
        }

        return ExportResult(
            archiveURL: destinationURL,
            photoCount: exportedPhotoCount,
            folderCount: mode == .categories ? snapshot.folders.count : 0
        )
    }

    private static func appendEntries(
        for photo: Photo,
        pathPrefix: String,
        directoryKey: String,
        paths: PhotoLibraryPaths,
        entries: inout [Entry],
        usedNames: inout [String: Set<String>]
    ) throws {
        let fileManager = FileManager.default
        let stillSource = paths.originalsURL.appendingPathComponent(photo.storageName)
        guard fileManager.fileExists(atPath: stillSource.path) else {
            throw PhotoLibraryError.exportFailed("照片“\(photo.originalName)”的原件已丢失。")
        }

        if photo.mediaKind == .livePhoto,
           let motionStorageName = photo.motionStorageName,
           let motionOriginalName = photo.motionOriginalName {
            let motionSource = paths.originalsURL.appendingPathComponent(motionStorageName)
            guard fileManager.fileExists(atPath: motionSource.path) else {
                throw PhotoLibraryError.exportFailed("Live Photo“\(photo.originalName)”的配对视频已丢失。")
            }
            let names = uniqueLivePhotoNames(
                stillOriginalName: safeComponent(photo.originalName),
                motionOriginalName: safeComponent(motionOriginalName),
                directoryKey: directoryKey,
                usedNames: &usedNames
            )
            entries.append(
                Entry(
                    name: pathPrefix + names.still,
                    sourceURL: stillSource,
                    isDirectory: false
                )
            )
            entries.append(
                Entry(
                    name: pathPrefix + names.motion,
                    sourceURL: motionSource,
                    isDirectory: false
                )
            )
        } else {
            let name = uniqueFileName(
                originalName: safeComponent(photo.originalName),
                directoryKey: directoryKey,
                usedNames: &usedNames
            )
            entries.append(
                Entry(name: pathPrefix + name, sourceURL: stillSource, isDirectory: false)
            )
        }
    }

    private static func safeComponent(_ value: String) -> String {
        let cleaned = value
            .replacingOccurrences(of: "/", with: "／")
            .replacingOccurrences(of: ":", with: "：")
            .replacingOccurrences(of: "\\", with: "＼")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "未命名"
        }
        return cleaned
    }

    private static func uniqueFileName(
        originalName: String,
        directoryKey: String,
        usedNames: inout [String: Set<String>]
    ) -> String {
        let safeName = safeComponent(originalName)
        let nsName = safeName as NSString
        let fileExtension = nsName.pathExtension
        let baseName = fileExtension.isEmpty ? safeName : nsName.deletingPathExtension
        var candidate = safeName
        var suffix = 2
        var used = usedNames[directoryKey, default: []]
        while used.contains(candidate.lowercased())
            || used.contains(baseMarker((candidate as NSString).deletingPathExtension)) {
            candidate = fileExtension.isEmpty ? "\(baseName) (\(suffix))" : "\(baseName) (\(suffix)).\(fileExtension)"
            suffix += 1
        }
        used.insert(candidate.lowercased())
        usedNames[directoryKey] = used
        return candidate
    }

    private static func uniqueLivePhotoNames(
        stillOriginalName: String,
        motionOriginalName: String,
        directoryKey: String,
        usedNames: inout [String: Set<String>]
    ) -> (still: String, motion: String) {
        let stillNS = stillOriginalName as NSString
        let motionNS = motionOriginalName as NSString
        let baseName = stillNS.deletingPathExtension
        let stillExtension = stillNS.pathExtension.isEmpty ? "img" : stillNS.pathExtension
        let motionExtension = motionNS.pathExtension.isEmpty ? "mov" : motionNS.pathExtension
        var suffix = 1
        var used = usedNames[directoryKey, default: []]

        while true {
            let tail = suffix == 1 ? "" : " (\(suffix))"
            let stillName = "\(baseName)\(tail).\(stillExtension)"
            let motionName = "\(baseName)\(tail).\(motionExtension)"
            let candidateBase = "\(baseName)\(tail)".lowercased()
            let sharesBaseWithExistingFile = used.contains { existing in
                guard existing != stillName.lowercased(),
                      existing != motionName.lowercased(),
                      !existing.hasPrefix("[base]") else {
                    return existing == baseMarker(candidateBase)
                }
                return (existing as NSString).deletingPathExtension.lowercased() == candidateBase
            }
            if !used.contains(stillName.lowercased()),
               !used.contains(motionName.lowercased()),
               !used.contains(baseMarker(candidateBase)),
               !sharesBaseWithExistingFile {
                used.insert(stillName.lowercased())
                used.insert(motionName.lowercased())
                used.insert(baseMarker(candidateBase))
                usedNames[directoryKey] = used
                return (stillName, motionName)
            }
            suffix += 1
        }
    }

    private static func baseMarker(_ baseName: String) -> String {
        "[base]\(baseName.lowercased())"
    }
}

private final class ZIPStoreWriter {
    private struct CentralRecord {
        let name: Data
        let crc32: UInt32
        let size: UInt64
        let localOffset: UInt64
        let modifiedTime: UInt16
        let modifiedDate: UInt16
        let isDirectory: Bool
    }

    private static let utf8Flag: UInt16 = 0x0800
    private static let versionNeeded: UInt16 = 45
    private static let versionMadeBy: UInt16 = (3 << 8) | 45
    private static let zip64ExtraID: UInt16 = 0x0001
    private static let maximum32: UInt64 = 0xFFFF_FFFF
    private static let maximum16: UInt64 = 0xFFFF

    private let handle: FileHandle
    private let modifiedTime: UInt16
    private let modifiedDate: UInt16
    private var offset: UInt64 = 0
    private var records: [CentralRecord] = []

    init(outputURL: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: outputURL.path) {
            try fileManager.removeItem(at: outputURL)
        }
        guard fileManager.createFile(atPath: outputURL.path, contents: nil) else {
            throw PhotoLibraryError.exportFailed("无法创建临时压缩包。")
        }
        handle = try FileHandle(forWritingTo: outputURL)
        (modifiedTime, modifiedDate) = Self.dosTimestamp(for: Date())
    }

    deinit {
        try? handle.close()
    }

    func addDirectory(name: String) throws {
        let entryName = name.hasSuffix("/") ? name : name + "/"
        let nameData = try encodedName(entryName)
        let localOffset = offset
        let (localHeader, localExtra) = makeLocalHeader(
            nameLength: UInt16(nameData.count),
            crc32: 0,
            size: 0,
            modifiedTime: modifiedTime,
            modifiedDate: modifiedDate
        )
        try write(localHeader)
        try write(nameData)
        try write(localExtra)
        records.append(
            CentralRecord(
                name: nameData,
                crc32: 0,
                size: 0,
                localOffset: localOffset,
                modifiedTime: modifiedTime,
                modifiedDate: modifiedDate,
                isDirectory: true
            )
        )
    }

    func addFile(name: String, sourceURL: URL) throws {
        let nameData = try encodedName(name)
        let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey])
        guard let fileSize = values.fileSize, fileSize >= 0 else {
            throw PhotoLibraryError.exportFailed("无法读取“\(sourceURL.lastPathComponent)”的大小。")
        }
        let size = UInt64(fileSize)
        let localOffset = offset
        let (localHeader, localExtra) = makeLocalHeader(
            nameLength: UInt16(nameData.count),
            crc32: 0,
            size: size,
            modifiedTime: modifiedTime,
            modifiedDate: modifiedDate
        )
        try write(localHeader)
        try write(nameData)
        try write(localExtra)

        let sourceHandle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? sourceHandle.close() }
        var crc: UInt32 = 0
        var bytesWritten: UInt64 = 0
        while let data = try sourceHandle.read(upToCount: 1_048_576), !data.isEmpty {
            if Task.isCancelled {
                throw CancellationError()
            }
            crc = Self.updateCRC32(crc, data: data)
            try write(data)
            bytesWritten += UInt64(data.count)
        }
        guard bytesWritten == size else {
            throw PhotoLibraryError.exportFailed(
                "照片“\(sourceURL.lastPathComponent)”在导出期间发生了变化。"
            )
        }

        let crcOffset = localOffset + 14
        try handle.seek(toOffset: crcOffset)
        try handle.write(contentsOf: dataLE(crc))
        try handle.seekToEnd()
        offset = localOffset + UInt64(localHeader.count + nameData.count + localExtra.count) + size

        records.append(
            CentralRecord(
                name: nameData,
                crc32: crc,
                size: size,
                localOffset: localOffset,
                modifiedTime: modifiedTime,
                modifiedDate: modifiedDate,
                isDirectory: false
            )
        )
    }

    func finish() throws {
        let centralDirectoryOffset = offset
        for record in records {
            let central = makeCentralRecord(record)
            try write(central)
        }
        let centralDirectorySize = offset - centralDirectoryOffset

        let requiresZIP64 =
            UInt64(records.count) >= Self.maximum16
            || centralDirectorySize >= Self.maximum32
            || centralDirectoryOffset >= Self.maximum32
        if requiresZIP64 {
            let zip64EndOffset = offset
            try write(makeZIP64EndRecord(
                centralDirectorySize: centralDirectorySize,
                centralDirectoryOffset: centralDirectoryOffset
            ))
            try write(makeZIP64Locator(zip64EndOffset: zip64EndOffset))
        }

        try write(makeEndRecord(
            centralDirectorySize: centralDirectorySize,
            centralDirectoryOffset: centralDirectoryOffset,
            requiresZIP64: requiresZIP64
        ))
        try handle.synchronize()
        try handle.close()
    }

    private func makeLocalHeader(
        nameLength: UInt16,
        crc32: UInt32,
        size: UInt64,
        modifiedTime: UInt16,
        modifiedDate: UInt16
    ) -> (header: Data, extra: Data) {
        let needsZIP64Size = size >= Self.maximum32
        let zip64Data = needsZIP64Size ? dataLE(size) + dataLE(size) : Data()
        let extra = needsZIP64Size
            ? dataLE(Self.zip64ExtraID) + dataLE(UInt16(zip64Data.count)) + zip64Data
            : Data()

        var header = Data()
        header.appendLE(UInt32(0x0403_4B50))
        header.appendLE(Self.versionNeeded)
        header.appendLE(Self.utf8Flag)
        header.appendLE(UInt16(0))
        header.appendLE(modifiedTime)
        header.appendLE(modifiedDate)
        header.appendLE(crc32)
        header.appendLE(needsZIP64Size ? UInt32.max : UInt32(size))
        header.appendLE(needsZIP64Size ? UInt32.max : UInt32(size))
        header.appendLE(nameLength)
        header.appendLE(UInt16(extra.count))
        return (header, extra)
    }

    private func makeCentralRecord(_ record: CentralRecord) -> Data {
        let needsZIP64Size = record.size >= Self.maximum32
        let needsZIP64Offset = record.localOffset >= Self.maximum32
        var zip64Payload = Data()
        if needsZIP64Size {
            zip64Payload.appendLE(record.size)
            zip64Payload.appendLE(record.size)
        }
        if needsZIP64Offset {
            zip64Payload.appendLE(record.localOffset)
        }
        let extra = zip64Payload.isEmpty
            ? Data()
            : dataLE(Self.zip64ExtraID) + dataLE(UInt16(zip64Payload.count)) + zip64Payload
        let externalAttributes: UInt32 = record.isDirectory
            ? (UInt32(0o040755) << 16) | 0x10
            : (UInt32(0o100644) << 16)

        var central = Data()
        central.appendLE(UInt32(0x0201_4B50))
        central.appendLE(Self.versionMadeBy)
        central.appendLE(Self.versionNeeded)
        central.appendLE(Self.utf8Flag)
        central.appendLE(UInt16(0))
        central.appendLE(record.modifiedTime)
        central.appendLE(record.modifiedDate)
        central.appendLE(record.crc32)
        central.appendLE(needsZIP64Size ? UInt32.max : UInt32(record.size))
        central.appendLE(needsZIP64Size ? UInt32.max : UInt32(record.size))
        central.appendLE(UInt16(record.name.count))
        central.appendLE(UInt16(extra.count))
        central.appendLE(UInt16(0))
        central.appendLE(UInt16(0))
        central.appendLE(UInt16(0))
        central.appendLE(externalAttributes)
        central.appendLE(needsZIP64Offset ? UInt32.max : UInt32(record.localOffset))
        central.append(record.name)
        central.append(extra)
        return central
    }

    private func makeZIP64EndRecord(
        centralDirectorySize: UInt64,
        centralDirectoryOffset: UInt64
    ) -> Data {
        var record = Data()
        record.appendLE(UInt32(0x0606_4B50))
        record.appendLE(UInt64(44))
        record.appendLE(Self.versionMadeBy)
        record.appendLE(Self.versionNeeded)
        record.appendLE(UInt32(0))
        record.appendLE(UInt32(0))
        record.appendLE(UInt64(records.count))
        record.appendLE(UInt64(records.count))
        record.appendLE(centralDirectorySize)
        record.appendLE(centralDirectoryOffset)
        return record
    }

    private func makeZIP64Locator(zip64EndOffset: UInt64) -> Data {
        var record = Data()
        record.appendLE(UInt32(0x0706_4B50))
        record.appendLE(UInt32(0))
        record.appendLE(zip64EndOffset)
        record.appendLE(UInt32(1))
        return record
    }

    private func makeEndRecord(
        centralDirectorySize: UInt64,
        centralDirectoryOffset: UInt64,
        requiresZIP64: Bool
    ) -> Data {
        let count = UInt64(records.count)
        var record = Data()
        record.appendLE(UInt32(0x0605_4B50))
        record.appendLE(UInt16(0))
        record.appendLE(UInt16(0))
        record.appendLE(count >= Self.maximum16 ? UInt16.max : UInt16(count))
        record.appendLE(count >= Self.maximum16 ? UInt16.max : UInt16(count))
        record.appendLE(centralDirectorySize >= Self.maximum32 ? UInt32.max : UInt32(centralDirectorySize))
        record.appendLE(centralDirectoryOffset >= Self.maximum32 ? UInt32.max : UInt32(centralDirectoryOffset))
        record.appendLE(UInt16(0))
        _ = requiresZIP64
        return record
    }

    private func encodedName(_ name: String) throws -> Data {
        guard let data = name.data(using: .utf8), data.count <= Int(UInt16.max) else {
            throw PhotoLibraryError.exportFailed("压缩包内的文件名过长或无法编码。")
        }
        return data
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    private func dataLE<T: FixedWidthInteger>(_ value: T) -> Data {
        var littleEndian = value.littleEndian
        return withUnsafeBytes(of: &littleEndian) { Data($0) }
    }

    private static func dosTimestamp(for date: Date) -> (UInt16, UInt16) {
        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date
        )
        let year = max(1980, min(2107, components.year ?? 1980))
        let month = max(1, min(12, components.month ?? 1))
        let day = max(1, min(31, components.day ?? 1))
        let hour = max(0, min(23, components.hour ?? 0))
        let minute = max(0, min(59, components.minute ?? 0))
        let second = max(0, min(59, components.second ?? 0))
        let time = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dateValue = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (time, dateValue)
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    private static func updateCRC32(_ current: UInt32, data: Data) -> UInt32 {
        var crc = current ^ 0xFFFF_FFFF
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}

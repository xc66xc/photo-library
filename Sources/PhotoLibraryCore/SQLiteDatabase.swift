import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum SQLiteDatabaseError: Error, LocalizedError {
    case openFailed(String)
    case executionFailed(String)
    case prepareFailed(String)
    case bindingFailed(String)
    case stepFailed(String)
    case constraintViolation(String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let message),
             .executionFailed(let message),
             .prepareFailed(let message),
             .bindingFailed(let message),
             .stepFailed(let message),
             .constraintViolation(let message):
            return message
        }
    }
}

final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(url: URL) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(url.path, &database, flags, nil)
        guard result == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "未知 SQLite 错误"
            if let database {
                sqlite3_close(database)
            }
            throw SQLiteDatabaseError.openFailed(message)
        }
        handle = database
        sqlite3_busy_timeout(database, 5_000)
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = NORMAL;")
    }

    deinit {
        if let handle {
            sqlite3_close(handle)
        }
    }

    func migrate() throws {
        try transaction {
            try execute(
                """
                CREATE TABLE IF NOT EXISTS folders (
                    id TEXT PRIMARY KEY NOT NULL,
                    parent_id TEXT REFERENCES folders(id) ON DELETE CASCADE,
                    name TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                """
            )
            try execute(
                """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_folders_sibling_name
                ON folders(COALESCE(parent_id, ''), lower(name));
                """
            )
            try execute("CREATE INDEX IF NOT EXISTS idx_folders_parent ON folders(parent_id);")
            try execute(
                """
                CREATE TABLE IF NOT EXISTS photos (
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
                    content_hash TEXT,
                    trashed_at REAL
                );
                """
            )
            try ensureColumn(
                table: "photos",
                column: "media_kind",
                definition: "TEXT NOT NULL DEFAULT 'photo'"
            )
            try ensureColumn(table: "photos", column: "motion_storage_name", definition: "TEXT")
            try ensureColumn(table: "photos", column: "motion_original_name", definition: "TEXT")
            try ensureColumn(table: "photos", column: "duration", definition: "REAL")
            try ensureColumn(table: "photos", column: "source_identifier", definition: "TEXT")
            try ensureColumn(table: "photos", column: "content_hash", definition: "TEXT")
            try ensureColumn(table: "photos", column: "trashed_at", definition: "REAL")
            try execute(
                """
                CREATE INDEX IF NOT EXISTS idx_photos_folder_imported
                ON photos(folder_id, imported_at DESC, id DESC);
                """
            )
            try execute(
                """
                CREATE INDEX IF NOT EXISTS idx_photos_imported
                ON photos(imported_at DESC, id DESC);
                """
            )
            try execute(
                """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_photos_source_identifier
                ON photos(source_identifier)
                WHERE source_identifier IS NOT NULL;
                """
            )
            try execute(
                """
                CREATE INDEX IF NOT EXISTS idx_photos_content_hash
                ON photos(content_hash)
                WHERE content_hash IS NOT NULL;
                """
            )
            try execute("PRAGMA user_version = 5;")
        }
    }

    func execute(_ sql: String) throws {
        guard let handle else {
            throw SQLiteDatabaseError.executionFailed("数据库未打开")
        }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? currentErrorMessage()
            sqlite3_free(errorMessage)
            throw SQLiteDatabaseError.executionFailed(message)
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try execute("COMMIT;")
            return value
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        guard let handle else {
            throw SQLiteDatabaseError.prepareFailed("数据库未打开")
        }
        return try SQLiteStatement(database: handle, sql: sql)
    }

    private func ensureColumn(table: String, column: String, definition: String) throws {
        let statement = try prepare("PRAGMA table_info(\(table));")
        var exists = false
        while try statement.step() {
            if statement.text(1) == column {
                exists = true
                break
            }
        }
        guard !exists else { return }
        try execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
    }

    func currentErrorMessage() -> String {
        guard let handle else { return "数据库未打开" }
        return String(cString: sqlite3_errmsg(handle))
    }

    func fetchSnapshot() throws -> LibrarySnapshot {
        LibrarySnapshot(photos: try fetchPhotos(), folders: try fetchFolders())
    }

    func fetchFolders() throws -> [PhotoFolder] {
        let statement = try prepare(
            """
            SELECT id, parent_id, name, created_at, updated_at
            FROM folders
            ORDER BY lower(name), created_at;
            """
        )
        var folders: [PhotoFolder] = []
        while try statement.step() {
            guard let id = UUID(uuidString: statement.text(0)),
                  let name = statement.optionalText(2),
                  let createdAt = statement.optionalDouble(3),
                  let updatedAt = statement.optionalDouble(4) else {
                continue
            }
            folders.append(
                PhotoFolder(
                    id: id,
                    parentID: statement.optionalText(1).flatMap(UUID.init(uuidString:)),
                    name: name,
                    createdAt: Date(timeIntervalSince1970: createdAt),
                    updatedAt: Date(timeIntervalSince1970: updatedAt)
                )
            )
        }
        return folders
    }

    func fetchPhotos() throws -> [Photo] {
        let statement = try prepare(
            """
            SELECT id, folder_id, original_name, storage_name, thumbnail_name,
                   story, imported_at, captured_at, width, height, file_size,
                   media_kind, motion_storage_name, motion_original_name, duration,
                   source_identifier, content_hash, trashed_at
            FROM photos
            ORDER BY imported_at DESC, id DESC;
            """
        )
        var photos: [Photo] = []
        while try statement.step() {
            guard let id = UUID(uuidString: statement.text(0)),
                  let originalName = statement.optionalText(2),
                  let storageName = statement.optionalText(3),
                  let thumbnailName = statement.optionalText(4),
                  let importedAt = statement.optionalDouble(6) else {
                continue
            }
            photos.append(
                Photo(
                    id: id,
                    folderID: statement.optionalText(1).flatMap(UUID.init(uuidString:)),
                    originalName: originalName,
                    storageName: storageName,
                    thumbnailName: thumbnailName,
                    story: statement.optionalText(5) ?? "",
                    importedAt: Date(timeIntervalSince1970: importedAt),
                    capturedAt: statement.optionalDouble(7).map(Date.init(timeIntervalSince1970:)),
                    width: statement.integer(8),
                    height: statement.integer(9),
                    fileSize: statement.integer64(10),
                    mediaKind: MediaKind(rawValue: statement.optionalText(11) ?? "") ?? .photo,
                    motionStorageName: statement.optionalText(12),
                    motionOriginalName: statement.optionalText(13),
                    duration: statement.optionalDouble(14),
                    sourceIdentifier: statement.optionalText(15),
                    contentHash: statement.optionalText(16),
                    trashedAt: statement.optionalDouble(17).map {
                        Date(timeIntervalSince1970: $0)
                    }
                )
            )
        }
        return photos
    }

    func insertPhoto(_ photo: Photo) throws {
        let statement = try prepare(
            """
            INSERT INTO photos (
                id, folder_id, original_name, storage_name, thumbnail_name,
                story, imported_at, captured_at, width, height, file_size,
                media_kind, motion_storage_name, motion_original_name, duration,
                source_identifier, content_hash, trashed_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        )
        try statement.bind(0, photo.id.uuidString)
        try statement.bindOptional(1, photo.folderID?.uuidString)
        try statement.bind(2, photo.originalName)
        try statement.bind(3, photo.storageName)
        try statement.bind(4, photo.thumbnailName)
        try statement.bind(5, photo.story)
        try statement.bind(6, photo.importedAt.timeIntervalSince1970)
        try statement.bindOptional(7, photo.capturedAt?.timeIntervalSince1970)
        try statement.bind(8, photo.width)
        try statement.bind(9, photo.height)
        try statement.bind(10, photo.fileSize)
        try statement.bind(11, photo.mediaKind.rawValue)
        try statement.bindOptional(12, photo.motionStorageName)
        try statement.bindOptional(13, photo.motionOriginalName)
        try statement.bindOptional(14, photo.duration)
        try statement.bindOptional(15, photo.sourceIdentifier)
        try statement.bindOptional(16, photo.contentHash)
        try statement.bindOptional(17, photo.trashedAt?.timeIntervalSince1970)
        try statement.stepToCompletion()
    }

    func fetchSourceIdentifiers() throws -> Set<String> {
        let statement = try prepare(
            "SELECT source_identifier FROM photos WHERE source_identifier IS NOT NULL;"
        )
        var identifiers = Set<String>()
        while try statement.step() {
            if let value = statement.optionalText(0) {
                identifiers.insert(value)
            }
        }
        return identifiers
    }

    func updateContentHash(photoID: UUID, hash: String) throws {
        let statement = try prepare("UPDATE photos SET content_hash = ? WHERE id = ?;")
        try statement.bind(0, hash)
        try statement.bind(1, photoID.uuidString)
        try statement.stepToCompletion()
    }

    func trashPhotos(ids: [UUID], at date: Date = Date()) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        return try transaction {
            let statement = try prepare(
                "UPDATE photos SET trashed_at = ? WHERE id = ? AND trashed_at IS NULL;"
            )
            var changed = 0
            for id in Set(ids) {
                try statement.reset()
                try statement.bind(0, date.timeIntervalSince1970)
                try statement.bind(1, id.uuidString)
                try statement.stepToCompletion()
                changed += changeCount()
            }
            return changed
        }
    }

    func restorePhotos(ids: [UUID]) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        return try transaction {
            let statement = try prepare(
                "UPDATE photos SET trashed_at = NULL WHERE id = ? AND trashed_at IS NOT NULL;"
            )
            var changed = 0
            for id in Set(ids) {
                try statement.reset()
                try statement.bind(0, id.uuidString)
                try statement.stepToCompletion()
                changed += changeCount()
            }
            return changed
        }
    }

    func insertFolder(_ folder: PhotoFolder) throws {
        let statement = try prepare(
            "INSERT INTO folders (id, parent_id, name, created_at, updated_at) VALUES (?, ?, ?, ?, ?);"
        )
        try statement.bind(0, folder.id.uuidString)
        try statement.bindOptional(1, folder.parentID?.uuidString)
        try statement.bind(2, folder.name)
        try statement.bind(3, folder.createdAt.timeIntervalSince1970)
        try statement.bind(4, folder.updatedAt.timeIntervalSince1970)
        try statement.stepToCompletion()
    }

    func renameFolder(id: UUID, name: String) throws {
        let statement = try prepare("UPDATE folders SET name = ?, updated_at = ? WHERE id = ?;")
        try statement.bind(0, name)
        try statement.bind(1, Date().timeIntervalSince1970)
        try statement.bind(2, id.uuidString)
        try statement.stepToCompletion()
    }

    func folderExists(id: UUID) throws -> Bool {
        let statement = try prepare("SELECT 1 FROM folders WHERE id = ? LIMIT 1;")
        try statement.bind(0, id.uuidString)
        return try statement.step()
    }

    func deleteFolderSubtree(id: UUID) throws -> FolderDeletionResult {
        try transaction {
            let countStatement = try prepare(
                """
                WITH RECURSIVE subtree(id) AS (
                    SELECT id FROM folders WHERE id = ?
                    UNION ALL
                    SELECT f.id FROM folders f JOIN subtree s ON f.parent_id = s.id
                )
                SELECT
                    (SELECT COUNT(*) FROM subtree),
                    (SELECT COUNT(*) FROM photos
                     WHERE folder_id IN (SELECT id FROM subtree)
                       AND trashed_at IS NULL),
                    (SELECT COUNT(*) FROM photos
                     WHERE folder_id IN (SELECT id FROM subtree)
                       AND trashed_at IS NOT NULL);
                """
            )
            try countStatement.bind(0, id.uuidString)
            guard try countStatement.step() else {
                throw PhotoLibraryError.folderNotFound
            }
            let folderCount = Int(countStatement.integer64(0))
            let photoCount = Int(countStatement.integer64(1))
            let trashedPhotoCount = Int(countStatement.integer64(2))
            if folderCount == 0 {
                throw PhotoLibraryError.folderNotFound
            }

            let deleteStatement = try prepare("DELETE FROM folders WHERE id = ?;")
            try deleteStatement.bind(0, id.uuidString)
            try deleteStatement.stepToCompletion()
            return FolderDeletionResult(
                removedFolderCount: folderCount,
                unclassifiedPhotoCount: photoCount,
                trashedPhotoCount: trashedPhotoCount
            )
        }
    }

    func movePhotos(ids: [UUID], to folderID: UUID?) throws {
        try transaction {
            if let folderID, try !folderExists(id: folderID) {
                throw PhotoLibraryError.folderNotFound
            }
            let statement = try prepare(
                "UPDATE photos SET folder_id = ? WHERE id = ? AND trashed_at IS NULL;"
            )
            for id in ids {
                try statement.reset()
                try statement.bindOptional(0, folderID?.uuidString)
                try statement.bind(1, id.uuidString)
                try statement.stepToCompletion()
            }
        }
    }

    func updateStory(photoID: UUID, story: String) throws -> Bool {
        let statement = try prepare(
            "UPDATE photos SET story = ? WHERE id = ? AND trashed_at IS NULL;"
        )
        try statement.bind(0, story)
        try statement.bind(1, photoID.uuidString)
        try statement.stepToCompletion()
        return changeCount() > 0
    }

    func deletePhotos(ids: [UUID]) throws -> [String] {
        try transaction {
            var names: [String] = []
            let select = try prepare(
                """
                SELECT storage_name, thumbnail_name, motion_storage_name
                FROM photos
                WHERE id = ? AND trashed_at IS NOT NULL;
                """
            )
            var foundIDs = Set<UUID>()
            for id in ids {
                try select.reset()
                try select.bind(0, id.uuidString)
                if try select.step() {
                    foundIDs.insert(id)
                    if let storage = select.optionalText(0) {
                        names.append(storage)
                    }
                    if let thumbnail = select.optionalText(1) {
                        names.append(thumbnail)
                    }
                    if let motion = select.optionalText(2) {
                        names.append(motion)
                    }
                }
            }
            let delete = try prepare(
                "DELETE FROM photos WHERE id = ? AND trashed_at IS NOT NULL;"
            )
            for id in foundIDs {
                try delete.reset()
                try delete.bind(0, id.uuidString)
                try delete.stepToCompletion()
            }
            return names
        }
    }

    func emptyTrash() throws -> [String] {
        try transaction {
            let select = try prepare(
                "SELECT storage_name, thumbnail_name, motion_storage_name FROM photos WHERE trashed_at IS NOT NULL;"
            )
            var names: [String] = []
            while try select.step() {
                if let storage = select.optionalText(0) {
                    names.append(storage)
                }
                if let thumbnail = select.optionalText(1) {
                    names.append(thumbnail)
                }
                if let motion = select.optionalText(2) {
                    names.append(motion)
                }
            }
            try execute("DELETE FROM photos WHERE trashed_at IS NOT NULL;")
            return names
        }
    }

    private func changeCount() -> Int {
        guard let handle else { return 0 }
        return Int(sqlite3_changes(handle))
    }
}

final class SQLiteStatement {
    private let database: OpaquePointer
    private var statement: OpaquePointer?

    init(database: OpaquePointer, sql: String) throws {
        self.database = database
        if sqlite3_prepare_v2(database, sql, -1, &statement, nil) != SQLITE_OK {
            let message = String(cString: sqlite3_errmsg(database))
            throw SQLiteDatabaseError.prepareFailed(message)
        }
    }

    deinit {
        if let statement {
            sqlite3_finalize(statement)
        }
    }

    func reset() throws {
        guard let statement else { return }
        let resetResult = sqlite3_reset(statement)
        let clearResult = sqlite3_clear_bindings(statement)
        if resetResult != SQLITE_OK || clearResult != SQLITE_OK {
            throw SQLiteDatabaseError.bindingFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    func bind(_ index: Int32, _ value: String) throws {
        guard let statement else { return }
        if sqlite3_bind_text(statement, index + 1, value, -1, sqliteTransient) != SQLITE_OK {
            throw SQLiteDatabaseError.bindingFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    func bind(_ index: Int32, _ value: Int) throws {
        guard let statement else { return }
        if sqlite3_bind_int64(statement, index + 1, sqlite3_int64(value)) != SQLITE_OK {
            throw SQLiteDatabaseError.bindingFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    func bind(_ index: Int32, _ value: Int64) throws {
        guard let statement else { return }
        if sqlite3_bind_int64(statement, index + 1, sqlite3_int64(value)) != SQLITE_OK {
            throw SQLiteDatabaseError.bindingFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    func bind(_ index: Int32, _ value: Double) throws {
        guard let statement else { return }
        if sqlite3_bind_double(statement, index + 1, value) != SQLITE_OK {
            throw SQLiteDatabaseError.bindingFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    func bindOptional(_ index: Int32, _ value: String?) throws {
        guard let statement else { return }
        let result: Int32
        if let value {
            result = sqlite3_bind_text(statement, index + 1, value, -1, sqliteTransient)
        } else {
            result = sqlite3_bind_null(statement, index + 1)
        }
        if result != SQLITE_OK {
            throw SQLiteDatabaseError.bindingFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    func bindOptional(_ index: Int32, _ value: Double?) throws {
        guard let statement else { return }
        let result: Int32
        if let value {
            result = sqlite3_bind_double(statement, index + 1, value)
        } else {
            result = sqlite3_bind_null(statement, index + 1)
        }
        if result != SQLITE_OK {
            throw SQLiteDatabaseError.bindingFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    func step() throws -> Bool {
        guard let statement else { return false }
        let result = sqlite3_step(statement)
        switch result {
        case SQLITE_ROW:
            return true
        case SQLITE_DONE:
            return false
        case SQLITE_CONSTRAINT:
            throw SQLiteDatabaseError.constraintViolation(String(cString: sqlite3_errmsg(database)))
        default:
            throw SQLiteDatabaseError.stepFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    func stepToCompletion() throws {
        if try step() {
            throw SQLiteDatabaseError.executionFailed("SQL 返回了意外结果行")
        }
    }

    func text(_ index: Int32) -> String {
        guard let statement, let pointer = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: pointer)
    }

    func optionalText(_ index: Int32) -> String? {
        guard let statement, sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return text(index)
    }

    func integer(_ index: Int32) -> Int {
        guard let statement else { return 0 }
        return Int(sqlite3_column_int64(statement, index))
    }

    func integer64(_ index: Int32) -> Int64 {
        guard let statement else { return 0 }
        return Int64(sqlite3_column_int64(statement, index))
    }

    func optionalDouble(_ index: Int32) -> Double? {
        guard let statement, sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(statement, index)
    }
}

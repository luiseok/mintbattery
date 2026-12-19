import Foundation
import GRDB

/// Opens the history file without changing one that this version cannot use.
enum HistoryFile {
    static func open(_ url: URL) throws -> DatabaseQueue {
        try makePrivateFolder(url.deletingLastPathComponent())
        if try !createIfMissing(url) { try checkHeader(url) }
        // Before opening: SQLite opens a file it may not write as read-only, without an error.
        guard chmod(url.path, 0o600) == 0 else { throw HistoryError.cannotOpen }

        var configuration = Configuration()
        configuration.busyMode = .timeout(1)
        configuration.prepareDatabase { try $0.execute(sql: "PRAGMA secure_delete = ON") }
        // SQLite rolls back an interrupted transaction here. Nothing else is written before the checks.
        let database = try DatabaseQueue(path: url.path, configuration: configuration)
        try database.read { db in
            if try Schema.migrator.hasBeenSuperseded(db) { throw HistoryError.newerVersion }
            guard try String.fetchOne(db, sql: "PRAGMA quick_check(1)") == "ok" else { throw HistoryError.cannotOpen }
        }
        try Schema.migrator.migrate(database)
        // Not worth refusing the history for; a failure leaves the mark for the next time.
        if try database.read(PendingCleanUp.isMarked) { try? PendingCleanUp.finish(database) }
        return database
    }

    /// Looks at the file before SQLite does: merely opening a WAL database writes to the files
    /// beside it, and recovering a newer version's journal is up to that version.
    /// An interrupted first write can leave the header all zero. There is nothing to protect
    /// then, so SQLite decides: it recovers the file from its journal or refuses it.
    /// https://www.sqlite.org/fileformat2.html#the_database_header
    private static func checkHeader(_ url: URL) throws {
        // Closing this drops any lock SQLite holds on the file for this process, so do not open
        // a second store while the first one is writing.
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let header = try file.read(upToCount: 100), header.count == 100,
              header.starts(with: Data("SQLite format 3\0".utf8)) || header == Data(count: 100)
        else { throw HistoryError.cannotOpen }
        let usesWAL = header[18...19].contains(2)
        let userVersion = header[60..<64].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        if usesWAL || userVersion > Schema.migrator.migrations.count { throw HistoryError.newerVersion }
    }

    /// Folders above the app's own are created with the usual permissions.
    private static func makePrivateFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(
            at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        // mkdir and open take the permissions, so the new item is never readable by others.
        if mkdir(folder.path, 0o700) == 0 { return }
        guard errno == EEXIST, chmod(folder.path, 0o700) == 0 else { throw HistoryError.cannotOpen }
    }

    /// Returns whether the file is new. An empty file counts as new. SQLite gives its journal
    /// the permissions of this file.
    private static func createIfMissing(_ url: URL) throws -> Bool {
        let descriptor = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        if descriptor >= 0 {
            Darwin.close(descriptor)
            return true
        }
        guard errno == EEXIST else { throw HistoryError.cannotOpen }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return attributes[.size] as? Int == 0
    }
}

/// SQLite can leave copies of deleted entries in unused parts of a page, even with
/// secure_delete. Rebuilding the file drops them, but cannot be part of the transaction that
/// deletes. So that transaction also sets `application_id`, a number in the file's header that
/// SQLite leaves to the application: it needs no table, and is committed or rolled back with
/// the deletion. 0, the default, means that nothing is pending.
enum PendingCleanUp {
    static func mark(_ db: Database) throws {
        try db.execute(sql: "PRAGMA application_id = 1")
    }

    static func isMarked(_ db: Database) throws -> Bool {
        try Int.fetchOne(db, sql: "PRAGMA application_id") != 0
    }

    static func finish(_ database: DatabaseQueue) throws {
        try database.vacuum()
        try database.write { try $0.execute(sql: "PRAGMA application_id = 0") }
    }
}

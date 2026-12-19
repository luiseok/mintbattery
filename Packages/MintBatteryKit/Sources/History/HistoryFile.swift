import Foundation
import GRDB

/// Opens the history file without changing one that this version cannot use.
enum HistoryFile {
    static func open(_ url: URL) throws -> DatabaseQueue {
        try makePrivateFolder(url.deletingLastPathComponent())
        if try !createIfMissing(url) { try checkWithoutWriting(url) }
        guard chmod(url.path, 0o600) == 0 else { throw HistoryError.cannotOpen }

        let database = try DatabaseQueue(path: url.path, configuration: configuration)
        // Opening for writing rolls back an interrupted transaction, which the check above
        // could not see past. Only now is it certain what the file contains.
        try database.read(check)
        try database.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = DELETE") }
        try Schema.migrator.migrate(database)
        return database
    }

    private static var configuration: Configuration {
        var configuration = Configuration()
        configuration.busyMode = .timeout(1)
        configuration.prepareDatabase { try $0.execute(sql: "PRAGMA secure_delete = ON") }
        return configuration
    }

    private static func check(_ db: Database) throws {
        if try Schema.migrator.hasBeenSuperseded(db) { throw HistoryError.newerVersion }
        guard try String.fetchOne(db, sql: "PRAGMA quick_check(1)") == "ok" else { throw HistoryError.cannotOpen }
    }

    private static func checkWithoutWriting(_ url: URL) throws {
        var readOnly = configuration
        readOnly.readonly = true
        // This version never uses WAL. Reading such a file normally writes its side files, so
        // read the main file alone, without locks.
        let path = try isWAL(url) ? url.absoluteURL.absoluteString + "?immutable=1" : url.path
        do {
            let database = try DatabaseQueue(path: path, configuration: readOnly)
            try database.read(check)
            try database.close()
        } catch let error as DatabaseError where error.extendedResultCode == .SQLITE_READONLY_ROLLBACK {
            // A crash during a write left a journal that a read-only connection may not apply.
            // SQLite discards a journal it does not recognize, so accept only a real one.
            guard try prefix(of: url.path + "-journal", count: journalMagic.count) == journalMagic else { throw error }
        }
    }

    /// https://www.sqlite.org/fileformat2.html#the_rollback_journal
    private static let journalMagic = Data([0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7])

    /// https://www.sqlite.org/fileformat2.html#file_format_version_numbers
    private static func isWAL(_ url: URL) throws -> Bool {
        let header = try prefix(of: url.path, count: 20)
        return header.count == 20 && header.starts(with: Data("SQLite format 3\0".utf8)) && header[18...].contains(2)
    }

    private static func prefix(of path: String, count: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? file.close() }
        return try file.read(upToCount: count) ?? Data()
    }

    // MARK: - Private files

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

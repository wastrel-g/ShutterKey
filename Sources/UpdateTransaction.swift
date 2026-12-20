import Darwin
import Foundation

/// A directory descriptor stays stable when the two app bundles trade names.
final class InstallationLock: Sendable {
    private let descriptor: Int32

    init(_ target: URL) throws {
        let directory = target.deletingLastPathComponent()
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw UpdateFailure.location }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw code == EWOULDBLOCK ? UpdateFailure.busy : UpdateFailure.location
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

struct UpdateTransaction: Codable, Equatable, Sendable {
    let token: UUID
    let original: ReleaseApp.Identity
    let replacement: ReleaseApp.Identity
}

struct UpdateFiles: Sendable {
    let target: URL
    let root: URL
    var journal: URL { root.appendingPathComponent("transaction.json") }

    init(_ target: URL) {
        self.target = target.standardizedFileURL
        // Keep the journal and rollback copy on the installation volume, including external volumes.
        root = target.deletingLastPathComponent().appendingPathComponent(
            ".\(target.lastPathComponent).update", isDirectory: true)
    }

    func directory(_ token: UUID) -> URL {
        root.appendingPathComponent(token.uuidString, isDirectory: true)
    }

    func candidate(_ token: UUID) -> URL {
        directory(token).appendingPathComponent("ShutterKey.app", isDirectory: true)
    }

    func ready(_ token: UUID) -> URL {
        directory(token).appendingPathComponent("ready")
    }

    func aborted(_ token: UUID) -> URL {
        directory(token).appendingPathComponent("aborted")
    }

    func create(_ token: UUID) throws {
        if mkdir(root.path, 0o700) != 0 && errno != EEXIST { throw UpdateFailure.location }
        guard trusted(root), !hasJournal else { throw UpdateFailure.recovery }
        guard mkdir(directory(token).path, 0o700) == 0 else { throw UpdateFailure.location }
    }

    var hasJournal: Bool {
        var info = stat()
        return lstat(journal.path, &info) == 0 || errno != ENOENT
    }

    func trusted(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    func record(_ transaction: UpdateTransaction) throws {
        guard trusted(root), trusted(directory(transaction.token)), !hasJournal else { throw UpdateFailure.recovery }
        try JSONEncoder().encode(transaction).write(to: journal, options: .atomic)
        let handle = try FileHandle(forWritingTo: journal)
        try handle.synchronize()
        try handle.close()
    }

    func transaction() throws -> UpdateTransaction {
        var info = stat()
        guard trusted(root), lstat(journal.path, &info) == 0, info.st_uid == geteuid(),
            info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= 8192,
            let data = try? Data(contentsOf: journal),
            let value = try? JSONDecoder().decode(UpdateTransaction.self, from: data),
            trusted(directory(value.token)), value.original.identifier == value.replacement.identifier,
            let old = ReleaseVersion(value.original.version), let new = ReleaseVersion(value.replacement.version),
            old < new, value.original.build < value.replacement.build
        else { throw UpdateFailure.recovery }
        return value
    }

    func matches(_ value: UpdateTransaction, exchanged: Bool) -> Bool {
        guard (try? transaction()) == value,
            let installed = try? ReleaseApp(target), let staged = try? ReleaseApp(candidate(value.token))
        else { return false }
        return installed.identity == (exchanged ? value.replacement : value.original)
            && staged.identity == (exchanged ? value.original : value.replacement)
    }

    func swap(_ value: UpdateTransaction, exchanged: Bool) throws {
        guard matches(value, exchanged: exchanged) else { throw UpdateFailure.recovery }
        guard renamex_np(target.path, candidate(value.token).path, UInt32(RENAME_SWAP)) == 0 else {
            throw exchanged ? UpdateFailure.recovery : UpdateFailure.location
        }
    }

    func discardUncommitted(_ token: UUID) {
        guard trusted(root), !hasJournal, trusted(directory(token)) else { return }
        try? FileManager.default.removeItem(at: directory(token))
        rmdir(root.path)
    }

    func finish(_ value: UpdateTransaction, exchanged: Bool) throws {
        guard matches(value, exchanged: exchanged) else { throw UpdateFailure.recovery }
        try FileManager.default.removeItem(at: journal)
        discardUncommitted(value.token)
    }
}

import Darwin
import Foundation

struct FolderIdentity: Codable, Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds: Int
    let birthNanoseconds: Int

    init(_ information: stat) {
        device = information.st_dev
        inode = information.st_ino
        birthSeconds = information.st_birthtimespec.tv_sec
        birthNanoseconds = information.st_birthtimespec.tv_nsec
    }
}

public struct TrashedFolder: Identifiable, Codable, Sendable {
    public let id: UUID
    public let originalPath: String
    public let trashPath: String
    public internal(set) var restoredAt: Date?
    let identity: FolderIdentity
    let originalParent: FolderIdentity

    init(id: UUID = UUID(), originalPath: String, trashPath: String, identity: FolderIdentity,
         originalParent: FolderIdentity, restoredAt: Date? = nil) {
        self.id = id
        self.originalPath = originalPath
        self.trashPath = trashPath
        self.identity = identity
        self.originalParent = originalParent
        self.restoredAt = restoredAt
    }
}

struct TrashMove: Codable, Sendable {
    var id = UUID()
    let originalPath: String
    let identity: FolderIdentity
    let originalParent: FolderIdentity
    let trashDirectory: String?

    var originalIsPresent: Bool { matches(at: originalPath) }

    func matches(at path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && FolderIdentity(info) == identity && canonicalPath(path) == path
    }

    func locate() -> TrashedFolder? {
        guard let trashDirectory,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: trashDirectory),
              let path = entries.lazy.map({ trashDirectory + "/" + $0 }).first(where: matches(at:)) else {
            return nil
        }
        return record(in: path)
    }

    func record(in path: String?) -> TrashedFolder {
        let suggested = trashDirectory.map {
            $0 + "/" + URL(fileURLWithPath: originalPath).lastPathComponent
        } ?? originalPath
        return TrashedFolder(id: id, originalPath: originalPath, trashPath: path ?? suggested,
                             identity: identity, originalParent: originalParent)
    }
}

enum TrashRestore {
    static func restore(_ folder: TrashedFolder) throws {
        let source = URL(fileURLWithPath: folder.trashPath)
        let destination = URL(fileURLWithPath: folder.originalPath)
        let parent = destination.deletingLastPathComponent()
        let destinationDirectory = try openDirectory(parent.path, message: "The original parent folder is unavailable.")
        defer { close(destinationDirectory) }
        var parentInfo = stat()
        guard fstat(destinationDirectory, &parentInfo) == 0, FolderIdentity(parentInfo) == folder.originalParent else {
            throw CleanupError.message("The original parent folder has changed.")
        }

        switch try entry(at: destination.lastPathComponent, in: destinationDirectory) {
        case .some(let current) where matches(current, folder):
            // A previous restore may have moved the folder just before its history could be saved.
            return
        case .some:
            throw CleanupError.message("A file or folder already exists at the original path.")
        case .none:
            break
        }

        // macOS may allow access to a specific trashed item without granting access to the Trash directory.
        let trashItem: stat?
        do {
            trashItem = try entry(at: source.path, in: AT_FDCWD)
        } catch let error as POSIXError where error.code == .EPERM || error.code == .EACCES {
            throw CleanupError.trashAccessRequired(source.path)
        }
        guard let item = trashItem, matches(item, folder),
              canonicalPath(source.path) == source.path else {
            throw CleanupError.message("The original folder is no longer at its recorded Trash location.")
        }

        // Rename within the original volume and have the kernel reject any destination that appeared after the check.
        guard renameatx_np(AT_FDCWD, source.path, destinationDirectory,
                          destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { throw CleanupError.message("A file or folder already exists at the original path.") }
            if code == EPERM || code == EACCES { throw CleanupError.trashAccessRequired(source.path) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    private static func matches(_ information: stat, _ folder: TrashedFolder) -> Bool {
        information.st_mode & S_IFMT == S_IFDIR && FolderIdentity(information) == folder.identity
    }

    private static func openDirectory(_ path: String, message: String) throws -> Int32 {
        guard canonicalPath(path) == path else { throw CleanupError.message(message) }
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { throw CleanupError.message(message) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return descriptor
    }

    private static func entry(at name: String, in directory: Int32) throws -> stat? {
        var information = stat()
        if fstatat(directory, name, &information, AT_SYMLINK_NOFOLLOW) == 0 { return information }
        let code = errno
        if code == ENOENT { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}

import Darwin
import Foundation

public func canonicalPath(_ path: String) -> String {
    // Foundation may shorten /private/var to /var, while the directory enumerator returns the physical path.
    guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
    defer { free(resolved) }
    return String(cString: resolved)
}

private func isInside(_ path: String, _ directory: String) -> Bool {
    path == directory || path.hasPrefix(directory == "/" ? "/" : directory + "/")
}

extension CleanupOptions {
    func validate() throws {
        guard !roots.isEmpty else { throw CleanupError.message("Add a project folder to scan.") }
        guard includeNodeModules || !outFolders.isEmpty else {
            throw CleanupError.message("Choose at least one cleanup target.")
        }
        guard (0...3650).contains(minimumAgeDays),
              (roots + exclusions + outFolders).allSatisfy({ path in
                  path == "/" || (path.hasPrefix("/") && !path.hasSuffix("/") && !path.contains("//")
                      && !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }))
              }) else {
            throw CleanupError.message("Check the job’s folder paths and minimum age.")
        }
        for folder in outFolders {
            guard URL(fileURLWithPath: folder).lastPathComponent == "out",
                  roots.contains(where: { folder != $0 && isInside(folder, $0) }) else {
                throw CleanupError.message("Choose an out folder inside one of the project folders.")
            }
        }
    }
}

public struct Candidate: Identifiable, Codable, Sendable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public let modified: Date
    fileprivate let identity: FolderIdentity
}

public struct ScanResult: Codable, Sendable {
    public var candidates: [Candidate] = []
    public var notes: [String] = []
    public var isIncomplete = false

    public var estimatedBytes: Int64 { candidates.reduce(0) { $0 + $1.size } }
}

public struct Scanner: Sendable {
    private var fileManager: FileManager { .default }
    private let directoryKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]

    public init() {}

    public func scan(_ options: CleanupOptions, measureSize: Bool = true) throws -> ScanResult {
        try options.validate()
        var result = ScanResult()
        var visited: Set<String> = []
        let cutoff = Date.now.addingTimeInterval(-Double(options.minimumAgeDays) * 86_400)
        let roots = options.roots.filter { root in
            guard (try? directoryInfo(root)) != nil else {
                result.notes.append("Project folder unavailable: \(root)")
                result.isIncomplete = true
                return false
            }
            return !options.exclusions.contains { isInside(root, $0) }
        }

        func consider(_ path: String) {
            guard visited.insert(path).inserted, !isExcluded(path, options: options) else { return }
            do {
                let info = try directoryInfo(path)
                let modified = modificationDate(info)
                guard options.minimumAgeDays == 0 || modified <= cutoff else { return }
                try verifyTarget(path, options: options)
                let candidate = Candidate(path: path, size: measureSize ? folderSize(path) : 0,
                                          modified: modified, identity: FolderIdentity(info))
                result.candidates.append(candidate)
            } catch CleanupError.message(let message) {
                result.notes.append("Skipped \(path): \(message)")
            } catch {
                result.notes.append("Skipped \(path): \(error.localizedDescription)")
                result.isIncomplete = true
            }
        }

        if options.includeNodeModules {
            for root in roots {
                guard let entries = fileManager.enumerator(
                    at: URL(fileURLWithPath: root), includingPropertiesForKeys: Array(directoryKeys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { url, error in
                        result.notes.append("Couldn’t read \(url.path): \(error.localizedDescription)")
                        result.isIncomplete = true
                        return true
                    }
                ) else {
                    result.notes.append("Couldn’t scan \(root).")
                    result.isIncomplete = true
                    continue
                }
                for case let url as URL in entries {
                    guard let values = try? url.resourceValues(forKeys: directoryKeys),
                          values.isDirectory == true, values.isSymbolicLink != true else { continue }
                    if options.exclusions.contains(where: { isInside(url.path, $0) }) {
                        entries.skipDescendants()
                    } else if url.lastPathComponent == "node_modules" {
                        entries.skipDescendants()
                        if hasPackageManifest(at: url.path) { consider(url.path) }
                    }
                }
            }
        }
        for folder in options.outFolders where roots.contains(where: { isInside(folder, $0) }) {
            if fileManager.fileExists(atPath: folder) { consider(folder) }
        }

        // An explicit target can contain another match. Only move the outer folder.
        let paths = Set(result.candidates.map(\.path))
        result.candidates = result.candidates.filter { candidate in
            var parent = URL(fileURLWithPath: candidate.path).deletingLastPathComponent()
            while parent.path != "/" {
                if paths.contains(parent.path) { return false }
                parent.deleteLastPathComponent()
            }
            return true
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return result
    }

    @discardableResult
    func moveToTrash(_ candidate: Candidate, options: CleanupOptions) throws -> TrashedFolder? {
        let info = try directoryInfo(candidate.path)
        guard FolderIdentity(info) == candidate.identity else {
            throw CleanupError.message("The folder changed since the scan. Preview the job again.")
        }
        let modified = modificationDate(info)
        guard modified == candidate.modified else {
            throw CleanupError.message("The folder was modified after the scan. Preview the job again.")
        }
        let cutoff = Date.now.addingTimeInterval(-Double(options.minimumAgeDays) * 86_400)
        guard options.minimumAgeDays == 0 || modified <= cutoff else {
            throw CleanupError.message("The folder was modified after the scan.")
        }
        try verifyTarget(candidate.path, options: options)
        let source = URL(fileURLWithPath: candidate.path)
        let parent = source.deletingLastPathComponent()
        let parentIdentity = try FolderIdentity(directoryInfo(parent.path))
        var destination: NSURL?
        try fileManager.trashItem(at: source, resultingItemURL: &destination)
        guard let destination = destination as URL? else { return nil }
        return TrashedFolder(originalPath: source.path, trashPath: destination.path, identity: candidate.identity,
                             originalParent: parentIdentity)
    }

    private func modificationDate(_ information: stat) -> Date {
        let stamp = information.st_mtimespec
        return Date(timeIntervalSince1970: Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1_000_000_000)
    }

    private func verifyTarget(_ path: String, options: CleanupOptions) throws {
        guard options.roots.contains(where: { path != $0 && isInside(path, $0) }),
              !isExcluded(path, options: options) else {
            throw CleanupError.message("The path is outside this job’s targets.")
        }
        let name = URL(fileURLWithPath: path).lastPathComponent
        let isNodeModules = name == "node_modules" && options.includeNodeModules && hasPackageManifest(at: path)
        guard isNodeModules || options.outFolders.contains(path) else {
            throw CleanupError.message("The folder is no longer a configured cleanup target.")
        }
        try verifyNoTrackedFiles(path)
    }

    private func isExcluded(_ path: String, options: CleanupOptions) -> Bool {
        options.exclusions.contains { isInside(path, $0) || isInside($0, path) }
    }

    private func directoryInfo(_ path: String) throws -> stat {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              canonicalPath(path) == path else {
            throw CleanupError.message("The path is unavailable or contains a symbolic link.")
        }
        return info
    }

    private func hasPackageManifest(at folder: String) -> Bool {
        let manifest = URL(fileURLWithPath: folder).deletingLastPathComponent().appending(path: "package.json")
        var info = stat()
        return lstat(manifest.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private func verifyNoTrackedFiles(_ path: String) throws {
        let url = URL(fileURLWithPath: path)
        if fileManager.fileExists(atPath: url.appending(path: ".git").path) {
            throw CleanupError.message("This folder is a Git repository.")
        }
        let parent = url.deletingLastPathComponent()
        var ancestor = parent
        while !fileManager.fileExists(atPath: ancestor.appending(path: ".git").path) {
            if ancestor.path == "/" { return }
            ancestor.deleteLastPathComponent()
        }

        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        let result = try Command.run("/usr/bin/git", ["--literal-pathspecs", "-C", parent.path,
                                                      "ls-files", "--cached", "-z", "--", url.lastPathComponent],
                                     environment: environment, limit: 1024)
        guard result.status == 0 else { throw CleanupError.scanFailure("Couldn’t verify the Git index.") }
        guard result.output.isEmpty else { throw CleanupError.message("This folder contains files tracked by Git.") }
    }

    private func folderSize(_ path: String) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let entries = fileManager.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: Array(keys)) else {
            return 0
        }
        return entries.reduce(into: Int64(0)) { size, entry in
            guard let url = entry as? URL, let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { return }
            size += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
    }
}

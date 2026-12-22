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
        guard hasTargets else {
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

    public var hasTargets: Bool { includeNodeModules || !outFolders.isEmpty || presets?.isEmpty == false }
}

public struct Candidate: Identifiable, Codable, Sendable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public let modified: Date
    fileprivate let identity: FolderIdentity
    fileprivate let treeStamp: TreeStamp?
}

private struct TreeStamp: Codable, Equatable, Sendable {
    var latestChange: Date
    var entries: Int
}

public struct ScanResult: Codable, Sendable {
    public var candidates: [Candidate] = []
    public var notes: [String] = []
    public var isIncomplete = false

    public var estimatedBytes: Int64 { candidates.reduce(0) { $0 + $1.size } }
    public var supportsCleanup: Bool { candidates.allSatisfy { $0.treeStamp != nil } }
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
            guard !options.exclusions.contains(where: { isInside(root, $0) }) else { return false }
            guard (try? directoryInfo(root)) != nil else {
                result.notes.append("Project folder unavailable: \(root)")
                result.isIncomplete = true
                return false
            }
            return true
        }

        func consider(_ path: String) {
            guard visited.insert(path).inserted, !isExcluded(path, options: options) else { return }
            do {
                let info = try directoryInfo(path)
                let modified = modificationDate(info)
                guard options.minimumAgeDays == 0 || modified <= cutoff else { return }
                try verifyTarget(path, options: options)
                let details = try inspectTree(path, root: info, measureSize: measureSize)
                let candidate = Candidate(path: path, size: details.size, modified: modified,
                                          identity: FolderIdentity(info), treeStamp: details.stamp)
                result.candidates.append(candidate)
            } catch CleanupError.message(let message) {
                result.notes.append("Skipped \(path): \(message)")
            } catch {
                result.notes.append("Skipped \(path): \(error.localizedDescription)")
                result.isIncomplete = true
            }
        }

        if options.includeNodeModules || options.presets?.isEmpty == false {
            for root in roots {
                guard let entries = fileManager.enumerator(
                    at: URL(fileURLWithPath: root), includingPropertiesForKeys: Array(directoryKeys),
                    options: [.skipsPackageDescendants],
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
                    let values: URLResourceValues
                    do {
                        values = try url.resourceValues(forKeys: directoryKeys)
                    } catch {
                        entries.skipDescendants()
                        result.notes.append("Couldn’t read \(url.path): \(error.localizedDescription)")
                        result.isIncomplete = true
                        continue
                    }
                    guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                    if options.exclusions.contains(where: { isInside(url.path, $0) }) {
                        entries.skipDescendants()
                    } else if url.lastPathComponent.hasPrefix(".") && url.lastPathComponent != ".next" {
                        entries.skipDescendants()
                    } else if url.lastPathComponent == "node_modules" {
                        entries.skipDescendants()
                        if options.includeNodeModules && hasPackageManifest(at: url.path) { consider(url.path) }
                    } else if isPresetTarget(url.path, options: options) {
                        entries.skipDescendants()
                        consider(url.path)
                    } else if url.lastPathComponent == ".next" {
                        entries.skipDescendants()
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
    func moveToTrash(_ candidate: Candidate, options: CleanupOptions,
                     beforeMove: (TrashMove) throws -> Void = { _ in }) throws -> TrashedFolder? {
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
        let stamp = try inspectTree(candidate.path, root: info, measureSize: false).stamp
        guard stamp == candidate.treeStamp else {
            throw CleanupError.message("The folder contents changed or the preview predates content checks. Preview the job again.")
        }
        let source = URL(fileURLWithPath: candidate.path)
        let parent = source.deletingLastPathComponent()
        let parentIdentity = try FolderIdentity(directoryInfo(parent.path))
        let trash = try? fileManager.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: source, create: false)
        let move = TrashMove(originalPath: source.path, identity: candidate.identity, originalParent: parentIdentity,
                             trashDirectory: trash.map { canonicalPath($0.path) })
        try beforeMove(move)
        var destination: NSURL?
        try fileManager.trashItem(at: source, resultingItemURL: &destination)
        guard let destination = destination as URL? else { return move.locate() }
        return move.record(in: canonicalPath(destination.path))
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
        guard isNodeModules || options.outFolders.contains(path) || isPresetTarget(path, options: options) else {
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

    private func isPresetTarget(_ path: String, options: CleanupOptions) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard let preset = CleanupPreset(rawValue: url.lastPathComponent), options.presets?.contains(preset) == true else {
            return false
        }
        let parent = url.deletingLastPathComponent()
        switch preset {
        case .next, .dist: return hasPackageManifest(at: path)
        case .rust: return fileManager.fileExists(atPath: parent.appending(path: "Cargo.toml").path)
        case .python:
            // This name is reserved for generated bytecode. Verify contents before using the preset.
            guard let entries = try? fileManager.contentsOfDirectory(atPath: path), !entries.isEmpty else { return false }
            return entries.allSatisfy { name in
                name.hasSuffix(".pyc") && (try? url.appending(path: name)
                    .resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map {
                        $0.isRegularFile == true && $0.isSymbolicLink != true
                    } == true
            }
        }
    }

    private func verifyNoTrackedFiles(_ path: String) throws {
        let url = URL(fileURLWithPath: path)
        if fileManager.fileExists(atPath: url.appending(path: ".git").path) {
            throw CleanupError.message("This folder is a Git repository.")
        }
        let parent = url.deletingLastPathComponent()
        var ancestor = parent
        while ancestor.path != "/" && !fileManager.fileExists(atPath: ancestor.appending(path: ".git").path) {
            ancestor.deleteLastPathComponent()
        }

        if fileManager.fileExists(atPath: ancestor.appending(path: ".git").path) {
            var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            environment["GIT_OPTIONAL_LOCKS"] = "0"
            let result = try Command.run("/usr/bin/git", ["--literal-pathspecs", "-C", parent.path,
                                                          "ls-files", "--cached", "-z", "--", url.lastPathComponent],
                                         environment: environment, limit: 1024)
            guard result.status == 0 else { throw CleanupError.scanFailure("Couldn’t verify the Git index.") }
            guard result.output.isEmpty else { throw CleanupError.message("This folder contains files tracked by Git.") }
        }
    }

    private func inspectTree(_ path: String, root: stat, measureSize: Bool) throws -> (stamp: TreeStamp, size: Int64) {
        func changeDate(_ info: stat) -> Date {
            Date(timeIntervalSince1970: Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1_000_000_000)
        }
        let url = URL(fileURLWithPath: path)
        var stamp = TreeStamp(latestChange: changeDate(root), entries: 0)
        var size: Int64 = 0
        var readError: Error?
        guard let entries = fileManager.enumerator(at: url, includingPropertiesForKeys: nil, errorHandler: { _, error in
            readError = error
            return false
        }) else {
            throw CleanupError.scanFailure("Couldn’t check for nested Git repositories.")
        }
        for case let entry as URL in entries {
            if entry.lastPathComponent.lowercased() == ".git" {
                throw CleanupError.message("This folder contains a nested Git repository.")
            }
            var info = stat()
            guard lstat(entry.path, &info) == 0 else {
                throw CleanupError.scanFailure("Couldn’t verify \(entry.path).")
            }
            stamp.entries += 1
            stamp.latestChange = max(stamp.latestChange, changeDate(info))
            if measureSize && info.st_mode & S_IFMT == S_IFREG {
                size += info.st_blocks * 512
            }
        }
        if let readError { throw CleanupError.scanFailure(readError.localizedDescription) }
        return (stamp, size)
    }
}

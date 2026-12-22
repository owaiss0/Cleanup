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
        guard !roots.isEmpty || toolCacheScan?.caches.isEmpty == false else {
            throw CleanupError.message("Add a project folder or choose a tool cache to scan.")
        }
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

    public var hasTargets: Bool {
        includeNodeModules || !outFolders.isEmpty || presets?.isEmpty == false || customFolderNames?.isEmpty == false
            || toolCacheScan?.caches.isEmpty == false
    }
}

public struct Candidate: Identifiable, Codable, Sendable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public let modified: Date
    public let toolCache: ToolCache?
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

    public func scan(_ options: CleanupOptions, measureSize: Bool = true, stayOnRootVolumes: Bool = false) throws -> ScanResult {
        try options.validate()
        try Task.checkCancellation()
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

        func consider(_ path: String, toolCache: ToolCache? = nil) throws {
            try Task.checkCancellation()
            guard visited.insert(path).inserted, toolCache != nil || !isExcluded(path, options: options) else { return }
            do {
                let info = try directoryInfo(path)
                let modified = modificationDate(info)
                guard options.minimumAgeDays == 0 || modified <= cutoff else { return }
                try verifyTarget(path, options: options, toolCache: toolCache)
                let details = try inspectTree(path, root: info, measureSize: measureSize)
                if toolCache != nil && options.minimumAgeDays > 0 && details.stamp.latestChange > cutoff { return }
                let candidate = Candidate(path: path, size: details.size, modified: modified,
                                          toolCache: toolCache, identity: FolderIdentity(info), treeStamp: details.stamp)
                result.candidates.append(candidate)
            } catch CleanupError.message(let message) {
                result.notes.append("Skipped \(path): \(message)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.notes.append("Skipped \(path): \(error.localizedDescription)")
                result.isIncomplete = true
            }
        }

        if options.includeNodeModules || options.presets?.isEmpty == false || options.customFolderNames?.isEmpty == false {
            for root in roots {
                try Task.checkCancellation()
                let rootDevice: dev_t?
                do {
                    rootDevice = stayOnRootVolumes ? try directoryInfo(root).st_dev : nil
                } catch {
                    result.notes.append("Scan location changed or became unavailable: \(root)")
                    result.isIncomplete = true
                    continue
                }
                guard let entries = fileManager.enumerator(
                    at: URL(fileURLWithPath: root), includingPropertiesForKeys: Array(directoryKeys),
                    options: [.skipsPackageDescendants],
                    errorHandler: { url, error in
                        result.notes.append("Couldn’t read \(url.path): \(error.localizedDescription)")
                        result.isIncomplete = true
                        return !Task.isCancelled
                    }
                ) else {
                    result.notes.append("Couldn’t scan \(root).")
                    result.isIncomplete = true
                    continue
                }
                for case let url as URL in entries {
                    try Task.checkCancellation()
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
                    let name = url.lastPathComponent
                    if name.caseInsensitiveCompare(".git") == .orderedSame
                        || options.exclusions.contains(where: { isInside(url.path, $0) })
                        || (name.hasPrefix(".") && !matchesConfiguredName(name, options: options)) {
                        entries.skipDescendants()
                        continue
                    }
                    if let rootDevice {
                        var info = stat()
                        guard lstat(url.path, &info) == 0 else {
                            result.notes.append("Couldn’t verify the volume for \(url.path).")
                            result.isIncomplete = true
                            entries.skipDescendants()
                            continue
                        }
                        guard info.st_dev == rootDevice else {
                            entries.skipDescendants()
                            continue
                        }
                    }
                    if matchesConfiguredName(name, options: options), isGeneratedTarget(url.path, options: options) {
                        guard !isExcluded(url.path, options: options) else { continue }
                        entries.skipDescendants()
                        try consider(url.path)
                    } else if name == "node_modules" || name.hasPrefix(".") {
                        entries.skipDescendants()
                    }
                }
            }
        }
        for folder in options.outFolders where roots.contains(where: { isInside(folder, $0) }) {
            if fileManager.fileExists(atPath: folder) { try consider(folder) }
        }
        if let toolScan = options.toolCacheScan {
            for cache in ToolCache.allCases where toolScan.caches.contains(cache) {
                try Task.checkCancellation()
                let paths: [String]
                do {
                    paths = try cache.paths(in: toolScan.home)
                } catch {
                    result.notes.append("Couldn’t scan \(cache.title): \(error.localizedDescription)")
                    result.isIncomplete = true
                    continue
                }
                for path in paths {
                    var info = stat()
                    if lstat(path, &info) == 0 {
                        try consider(path, toolCache: cache)
                    } else if errno != ENOENT && errno != ENOTDIR {
                        result.notes.append("Couldn’t read \(path): \(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).localizedDescription)")
                        result.isIncomplete = true
                    }
                }
            }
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
        try Task.checkCancellation()
        return result
    }

    @discardableResult
    func moveToTrash(_ candidate: Candidate, options: CleanupOptions,
                     beforeMove: (TrashMove) throws -> Void = { _ in }) throws -> TrashedFolder? {
        try Task.checkCancellation()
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
        try verifyTarget(candidate.path, options: options, toolCache: candidate.toolCache)
        let stamp = try inspectTree(candidate.path, root: info, measureSize: false).stamp
        guard stamp == candidate.treeStamp else {
            throw CleanupError.message("The folder contents changed or the preview predates content checks. Preview the job again.")
        }
        if candidate.toolCache != nil && options.minimumAgeDays > 0 && stamp.latestChange > cutoff {
            throw CleanupError.message("This cache was used more recently than the minimum age allows.")
        }
        let source = URL(fileURLWithPath: candidate.path)
        let parent = source.deletingLastPathComponent()
        let parentIdentity = try FolderIdentity(directoryInfo(parent.path))
        let trash = try? fileManager.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: source, create: false)
        let move = TrashMove(originalPath: source.path, identity: candidate.identity, originalParent: parentIdentity,
                             trashDirectory: trash.map { canonicalPath($0.path) })
        try Task.checkCancellation()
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

    private func verifyTarget(_ path: String, options: CleanupOptions, toolCache: ToolCache?) throws {
        if let toolCache {
            guard let scan = options.toolCacheScan, scan.caches.contains(toolCache),
                  try toolCache.paths(in: scan.home).contains(path) else {
                throw CleanupError.message("This path no longer matches the selected tool cache.")
            }
            try toolCache.verifyContents(at: path)
        } else {
            guard options.roots.contains(where: { path != $0 && isInside(path, $0) }),
                  !isExcluded(path, options: options) else {
                throw CleanupError.message("The path is outside this job’s targets.")
            }
            guard options.outFolders.contains(path) || isGeneratedTarget(path, options: options) else {
                throw CleanupError.message("The folder is no longer a configured cleanup target.")
            }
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

    private func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private func matchesConfiguredName(_ name: String, options: CleanupOptions) -> Bool {
        if options.customFolderNames?.contains(name) == true || name == "node_modules" && options.includeNodeModules {
            return true
        }
        return CleanupPreset(rawValue: name).map { options.presets?.contains($0) == true } ?? false
    }

    private func isGeneratedTarget(_ path: String, options: CleanupOptions) -> Bool {
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent()
        if options.customFolderNames?.contains(url.lastPathComponent) == true { return true }
        if url.lastPathComponent == "node_modules" {
            return options.includeNodeModules && isRegularFile(parent.appending(path: "package.json"))
        }
        guard let preset = CleanupPreset(rawValue: url.lastPathComponent), options.presets?.contains(preset) == true else {
            return false
        }
        switch preset {
        case .next, .dist:
            return isRegularFile(parent.appending(path: "package.json"))
        case .rust:
            return isRegularFile(parent.appending(path: "Cargo.toml"))
        case .swiftPM:
            return isRegularFile(parent.appending(path: "Package.swift"))
        case .svelteKit:
            return ["svelte.config.js", "svelte.config.ts", "svelte.config.mjs"]
                .contains { isRegularFile(parent.appending(path: $0)) }
        case .nuxt, .nuxtOutput:
            return ["nuxt.config.ts", "nuxt.config.js", "nuxt.config.mjs"]
                .contains { isRegularFile(parent.appending(path: $0)) }
        case .pytest:
            return isRegularFile(url.appending(path: "CACHEDIR.TAG"))
        case .ruff, .mypy:
            return isRegularFile(url.appending(path: "CACHEDIR.TAG"))
                || ["pyproject.toml", "ruff.toml", ".ruff.toml", "mypy.ini", ".mypy.ini", "setup.cfg"]
                    .contains { isRegularFile(parent.appending(path: $0)) }
        case .gradleCache, .gradleBuild:
            return ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]
                .contains { isRegularFile(parent.appending(path: $0)) }
        case .python:
            // This name is reserved for generated bytecode. Verify contents before using the preset.
            guard let entries = try? fileManager.contentsOfDirectory(atPath: path), !entries.isEmpty else { return false }
            return entries.allSatisfy { name in
                name.hasSuffix(".pyc") && isRegularFile(url.appending(path: name))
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
                                         environment: environment, limit: 1024, cancellable: true)
            try Task.checkCancellation()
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
            try Task.checkCancellation()
            if entry.lastPathComponent.lowercased() == ".git" {
                throw CleanupError.message("This folder contains a nested Git repository.")
            }
            var info = stat()
            guard lstat(entry.path, &info) == 0 else {
                throw CleanupError.scanFailure("Couldn’t verify \(entry.path).")
            }
            guard info.st_dev == root.st_dev else {
                throw CleanupError.message("This folder contains a separate mounted volume.")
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

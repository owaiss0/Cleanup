import Darwin
import Foundation

public struct QuickScanRequest: Sendable {
    public enum Scope: String, CaseIterable, Identifiable, Sendable {
        case selectedFolders = "Selected Folders"
        case thisMac = "This Mac"
        case toolCaches = "Tool Caches"

        public var id: Self { self }
    }

    public var scope: Scope = .selectedFolders
    public var folders: [String] = []
    public var includeNodeModules = true
    public var minimumAgeDays = 7
    public var presets: Set<CleanupPreset> = [.next, .python, .rust, .swiftPM, .svelteKit, .nuxt, .pytest]
    public var customFolderNames: Set<String> = []
    public var toolCaches: Set<ToolCache> = []

    public init() {}

    public static func isValidFolderName(_ name: String) -> Bool {
        let reserved = [".", "..", ".git", ".trash", ".trashes", ".fseventsd", ".spotlight-v100"]
        return !name.isEmpty && !reserved.contains(name.lowercased())
            && !name.contains("/") && !name.contains("\0") && !name.contains(where: \.isNewline)
    }

    public var canScan: Bool {
        let hasProjectTargets = includeNodeModules || !presets.isEmpty || !customFolderNames.isEmpty
        switch scope {
        case .selectedFolders: return !folders.isEmpty && hasProjectTargets
        case .thisMac: return hasProjectTargets || !toolCaches.isEmpty
        case .toolCaches: return !toolCaches.isEmpty
        }
    }

    public func scan() throws -> QuickScanPreview {
        let options = try makeOptions()
        let result = try Scanner().scan(options, stayOnRootVolumes: true)
        return QuickScanPreview(result: result, options: options)
    }

    private func makeOptions() throws -> CleanupOptions {
        guard customFolderNames.allSatisfy(Self.isValidFolderName) else {
            throw CleanupError.message("Enter an exact folder name without a path.")
        }

        let files = FileManager.default
        let home = canonicalPath(files.homeDirectoryForCurrentUser.path)
        let privateHomePaths = ["Library", ".Trash", ".bun", ".npm", ".yarn", ".gradle", ".cache"]
        let data = "/System/Volumes/Data"
        let protected = ["Applications", "System", "Library", "Volumes", "private", "dev", "usr",
                         "bin", "sbin", "etc", "var", "tmp", "cores", "home", "net", "opt"]
        var options = CleanupOptions()
        options.minimumAgeDays = minimumAgeDays
        if scope != .selectedFolders && !toolCaches.isEmpty {
            options.toolCacheScan = ToolCacheScan(caches: toolCaches, home: home)
        }
        if scope == .toolCaches {
            options.includeNodeModules = false
            return options
        }
        if scope == .thisMac {
            let shared = "/Users/Shared"
            let startupLocations = (try? files.contentsOfDirectory(atPath: data)) ?? []
            let ordinaryFolders = startupLocations.filter { name in
                !name.hasPrefix(".") && name != "Users"
                    && !protected.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
            }.compactMap { name -> String? in
                let url = URL(fileURLWithPath: data).appending(path: name)
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                      values.isDirectory == true, values.isSymbolicLink == false, values.isPackage != true else { return nil }
                return canonicalPath(url.path)
            }
            let startupDevice = device(at: data) ?? device(at: home)
            options.roots = ([home, shared] + ordinaryFolders).filter { path in
                guard let actualDevice = device(at: path), let startupDevice else { return false }
                return actualDevice == startupDevice
            }
            options.exclusions = privateHomePaths.map { home + "/" + $0 } + [shared + "/Library"]
        } else {
            options.roots = folders.map(canonicalPath)
            func logicalPath(_ path: String) -> String {
                if path == data { return "/" }
                return path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
            }
            let blocked = ["/Applications", "/System", "/Library", "/dev", "/bin", "/sbin", "/cores",
                           "/home", "/net", "/usr/bin", "/usr/sbin", "/usr/lib", "/usr/libexec", "/usr/share",
                           "/private/etc", "/private/var/audit", "/private/var/db", "/private/var/log",
                           "/private/var/root", "/private/var/run", "/private/var/vm"]
                + privateHomePaths.map { logicalPath(home) + "/" + $0 }
            let broadRoots = ["/", "/Volumes", "/usr", "/private", "/private/var", "/private/var/folders"]
            guard options.roots.allSatisfy({ root in
                let path = logicalPath(root)
                return !broadRoots.contains(path) && !blocked.contains(where: { path == $0 || path.hasPrefix($0 + "/") })
                    && !path.split(separator: "/").contains(where: { [".trash", ".trashes"].contains($0.lowercased()) })
            }) else {
                throw CleanupError.message("Choose project folders, or select This Mac to scan your startup disk’s project locations.")
            }
            options.exclusions = (blocked + blocked.map { data + $0 }).filter { exclusion in
                options.roots.contains { exclusion.hasPrefix($0 + "/") }
            }
        }
        options.includeNodeModules = includeNodeModules
        options.presets = presets
        options.customFolderNames = customFolderNames
        return options
    }

    private func device(at path: String) -> dev_t? {
        var information = stat()
        return stat(path, &information) == 0 ? information.st_dev : nil
    }
}

public struct QuickScanPreview: Sendable {
    public let result: ScanResult
    let options: CleanupOptions
}

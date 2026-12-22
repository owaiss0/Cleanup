import Darwin
import Foundation

public enum ToolCache: String, Codable, CaseIterable, Identifiable, Sendable {
    case bun, npm, yarnClassic, yarn, pnpm, homebrew, pip, gradle, composer, go

    public var id: Self { self }

    public var title: String {
        switch self {
        case .bun: "Bun package cache"
        case .npm: "npm download cache"
        case .yarnClassic: "Yarn Classic package cache"
        case .yarn: "Yarn global archives"
        case .pnpm: "pnpm registry metadata"
        case .homebrew: "Homebrew downloads"
        case .pip: "pip wheels and HTTP cache"
        case .gradle: "Gradle dependency downloads"
        case .composer: "Composer package archives"
        case .go: "Go build cache"
        }
    }

    public var note: String? {
        switch self {
        case .bun: "Preserves caches containing Bun’s shared package store."
        case .yarn: "Plug’n’Play projects may need yarn install to fetch archives again."
        default: nil
        }
    }

    func paths(in home: String) throws -> [String] {
        let relative: [String]
        switch self {
        case .bun: relative = [".bun/install/cache"]
        case .npm: relative = [".npm/_cacache"]
        case .yarnClassic: relative = ["Library/Caches/Yarn/v6"]
        case .yarn: relative = [".yarn/berry/cache", ".yarn/zpm/cache"]
        case .pnpm:
            let base = home + "/Library/Caches/pnpm"
            let entries = try directoryNames(at: base)
            let topLevel = entries.filter(isPnpmMetadata).map { base + "/" + $0 }
            let versioned = try entries.filter { isVersion($0, prefix: "v", allowDots: false) }.flatMap { version in
                let versionPath = base + "/" + version
                return try directoryNames(at: versionPath).filter(isPnpmMetadata).map { versionPath + "/" + $0 }
            }
            return topLevel + versioned
        case .homebrew: relative = ["Library/Caches/Homebrew/downloads"]
        case .pip: relative = ["Library/Caches/pip/http", "Library/Caches/pip/http-v2", "Library/Caches/pip/wheels"]
        case .gradle: relative = [".gradle/caches/modules-2"]
        case .composer: relative = ["Library/Caches/composer/files"]
        case .go: relative = ["Library/Caches/go-build"]
        }
        return relative.map { home + "/" + $0 }
    }

    func verifyContents(at path: String) throws {
        guard self == .bun else { return }
        var info = stat()
        if lstat(path + "/links", &info) == 0 {
            throw CleanupError.message("Bun’s shared package store is active here. Use bun pm cache prune for unused downloads.")
        }
        if errno != ENOENT {
            throw CleanupError.scanFailure("Couldn’t check whether Bun uses this cache as a shared package store.")
        }
    }

    private func directoryNames(at path: String) throws -> [String] {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return [] }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFDIR, canonicalPath(path) == path else {
            throw CleanupError.message("The cache path is unavailable or contains a symbolic link.")
        }
        return try FileManager.default.contentsOfDirectory(atPath: path)
    }

    private func isPnpmMetadata(_ name: String) -> Bool {
        name == "metadata" || isVersion(name, prefix: "metadata-v", allowDots: true)
    }

    private func isVersion(_ name: String, prefix: String, allowDots: Bool) -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let version = name.dropFirst(prefix.count)
        let parts = allowDots ? version.split(separator: ".", omittingEmptySubsequences: false) : [version]
        return !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
    }
}

struct ToolCacheScan: Codable, Equatable, Sendable {
    let caches: Set<ToolCache>
    let home: String
}

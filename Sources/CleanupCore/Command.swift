import Foundation

struct Command {
    let status: Int32
    let output: String

    static func run(_ program: String, _ arguments: [String], directory: URL? = nil,
                    environment: [String: String]? = nil, limit: Int = 256 * 1024) throws -> Command {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()

        var data = Data()
        var truncated = false
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 16 * 1024), !chunk.isEmpty {
            let remaining = limit - data.count
            data.append(chunk.prefix(remaining))
            truncated = truncated || chunk.count > remaining
        }
        process.waitUntilExit()
        var output = String(decoding: data, as: UTF8.self)
        if truncated { output += "\n[Output truncated]" }
        let status = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
        return Command(status: status, output: output)
    }
}

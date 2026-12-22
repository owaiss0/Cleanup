import Darwin
import Foundation

struct Command {
    let status: Int32
    let output: String
    let disposition: RunDisposition?

    static func run(_ program: String, _ arguments: [String], directory: URL? = nil,
                    environment: [String: String]? = nil, limit: Int = 256 * 1024,
                    timeout: Duration? = nil, cancellable: Bool = false,
                    onOutput: (@Sendable (String) -> Void)? = nil) throws -> Command {
        if cancellable && Task.isCancelled {
            return Command(status: 130, output: "", disposition: .cancelled)
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        let handle = pipe.fileHandleForReading
        let fd = handle.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try process.run()
        let pid = process.processIdentifier
        let signalTarget = getpgid(pid) == pid ? -pid : pid
        defer {
            if process.isRunning { _ = kill(signalTarget, SIGKILL) }
            try? handle.close()
        }

        let start = ContinuousClock.now
        var lastUpdate = start
        var data = Data()
        var lastOutputCount = 0
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var truncated = false
        var eof = false
        var disposition: RunDisposition?
        var stopping: ContinuousClock.Instant?

        func drainAvailableOutput() throws {
            // Bound each drain so high-volume output cannot starve cancellation.
            for _ in 0..<32 where !eof {
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    let remaining = limit - data.count
                    data.append(contentsOf: buffer.prefix(min(remaining, count)))
                    truncated = truncated || count > remaining
                } else if count == 0 {
                    eof = true
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                } else if errno != EINTR {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }

        while process.isRunning {
            let now = ContinuousClock.now
            if let stopping {
                if now >= stopping { _ = kill(signalTarget, SIGKILL) }
            } else {
                if cancellable && Task.isCancelled { disposition = .cancelled }
                else if let timeout, now - start >= timeout { disposition = .timedOut }
                if disposition != nil {
                    _ = kill(signalTarget, SIGTERM)
                    stopping = now.advanced(by: .seconds(1))
                }
            }
            if !eof {
                var readiness = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&readiness, 1, 50) > 0 { try drainAvailableOutput() }
            } else {
                Thread.sleep(forTimeInterval: 0.01)
            }
            if let onOutput, data.count != lastOutputCount, now - lastUpdate >= .milliseconds(200) {
                onOutput(String(decoding: data, as: UTF8.self))
                lastOutputCount = data.count
                lastUpdate = now
            }
        }
        // Descendants may retain the write end after the shell exits.
        process.waitUntilExit()
        if disposition != nil && signalTarget < 0 { _ = kill(signalTarget, SIGKILL) }
        try drainAvailableOutput()
        var output = String(decoding: data, as: UTF8.self)
        if truncated { output += "\n[Output truncated]" }
        let status = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
        return Command(status: status, output: output, disposition: disposition)
    }
}

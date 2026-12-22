import CleanupCore
import Foundation

let arguments = CommandLine.arguments

if arguments.dropFirst().elementsEqual(["--notification-smoke-test"]) {
    guard FailureNotification.hasAppBundle else {
        FileHandle.standardError.write(Data("The notification smoke test needs the packaged Cleanup runner.\n".utf8))
        exit(1)
    }
    let permission = await FailureNotification.permission()
    print("Cleanup notification bundle is available. Authorization: \(permission).")
    exit(permission == .unavailable ? 1 : 0)
}

guard arguments.count == 3, let id = UUID(uuidString: arguments[2]) else {
    FileHandle.standardError.write(Data("Usage: CleanupRunner <data-directory> <job-id>\n".utf8))
    exit(64)
}

let store = JobStore(directory: URL(fileURLWithPath: arguments[1], isDirectory: true))
do {
    let run = try JobRunner(store: store).run(id, trigger: .scheduled)
    if let run, let code = run.exitCode, code != 0, let job = try? store.load(id) {
        do {
            try await FailureNotification(job: job, run: run)?.deliver()
        } catch {
            FileHandle.standardError.write(Data("Couldn’t send a notification: \(error.localizedDescription)\n".utf8))
        }
    }
    exit(run?.exitCode ?? 0)
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}

import CleanupCore
import Foundation

let arguments = CommandLine.arguments
if arguments.count != 3 || UUID(uuidString: arguments[2]) == nil {
    FileHandle.standardError.write(Data("Usage: CleanupRunner <data-directory> <job-id>\n".utf8))
    exit(64)
}

let store = JobStore(directory: URL(fileURLWithPath: arguments[1], isDirectory: true))
if let id = UUID(uuidString: arguments[2]) {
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
    } catch CleanupError.busy {
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

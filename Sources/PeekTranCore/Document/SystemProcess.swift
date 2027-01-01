import Foundation

/// Runs a system tool (`/usr/bin/unzip`, `/usr/bin/zip`) with a cap on how much
/// output is read and how long it may run. Document files are untrusted: a
/// tool that is made to produce gigabytes, or to hang, is stopped.
enum SystemProcess {
    struct Failure: Error { let reason: String }

    /// Returns the tool's standard output. Throws `Failure` when it cannot be started, writes more
    /// than `outputLimit` bytes, runs longer than `timeout`, or exits with a non-zero status.
    static func run(
        _ executable: String, _ arguments: [String], currentDirectory: URL? = nil,
        outputLimit: Int, timeout: TimeInterval = 60
    ) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure(reason: "cannot start \(executable)") }

        let state = NSLock()
        var timedOut = false
        let timer = DispatchWorkItem {
            state.lock(); timedOut = true; state.unlock()
            process.terminate()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)

        var data = Data()
        var overflow = false
        let reader = pipe.fileHandleForReading
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > outputLimit {
                overflow = true
                process.terminate()
                break
            }
        }
        if overflow {
            // Drain so the child can exit.
            while !reader.availableData.isEmpty {}
        }
        process.waitUntilExit()
        timer.cancel()
        state.lock(); let didTimeOut = timedOut; state.unlock()
        if overflow { throw Failure(reason: "output too large") }
        if didTimeOut { throw Failure(reason: "timed out") }
        guard process.terminationStatus == 0 else { throw Failure(reason: "exit \(process.terminationStatus)") }
        return data
    }
}

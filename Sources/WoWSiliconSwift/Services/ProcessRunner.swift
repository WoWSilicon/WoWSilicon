import Foundation
import Darwin

enum ProcessRunnerError: LocalizedError {
    case timedOut(TimeInterval)
    case launchFailed(String)
    case terminationFailed

    var errorDescription: String? {
        switch self {
        case .timedOut(let seconds):
            return "Process timed out after \(Int(seconds)) seconds."
        case .launchFailed(let reason):
            return reason
        case .terminationFailed:
            return "Process did not exit after termination."
        }
    }
}

struct ProcessRunResult {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        let combined = [stdout, stderr]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return combined
    }
}

enum ProcessRunner {
    @discardableResult
    static func run(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        timeout: TimeInterval? = nil
    ) throws -> ProcessRunResult {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }

        let fileManager = FileManager.default
        let captureDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("WoWSiliconProcess-\(UUID().uuidString)", isDirectory: true)
        let stdoutURL = captureDirectory.appendingPathComponent("stdout")
        let stderrURL = captureDirectory.appendingPathComponent("stderr")
        let stdoutHandle: FileHandle
        let stderrHandle: FileHandle

        do {
            try fileManager.createDirectory(
                at: captureDirectory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            fileManager.createFile(atPath: stdoutURL.path, contents: nil)
            fileManager.createFile(atPath: stderrURL.path, contents: nil)
            stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
            stderrHandle = try FileHandle(forWritingTo: stderrURL)
        } catch {
            try? fileManager.removeItem(at: captureDirectory)
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }

        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle

        defer {
            try? stdoutHandle.close()
            try? stderrHandle.close()
            try? fileManager.removeItem(at: captureDirectory)
        }

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }

        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }

        try awaitExit(process, semaphore: semaphore, timeout: timeout)

        try? stdoutHandle.close()
        try? stderrHandle.close()

        let stdoutString = (try? String(contentsOf: stdoutURL, encoding: .utf8)) ?? ""
        let stderrString = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""

        return ProcessRunResult(
            exitCode: process.terminationStatus,
            stdout: stdoutString,
            stderr: stderrString
        )
    }

    @discardableResult
    static func runWithBoundedOutput(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        timeout: TimeInterval? = nil,
        maximumOutputBytes: Int = 1_048_576
    ) throws -> ProcessRunResult {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutCapture = BoundedOutputCapture(maximumBytes: maximumOutputBytes)
        let stderrCapture = BoundedOutputCapture(maximumBytes: maximumOutputBytes)
        let stdoutRead = stdoutPipe.fileHandleForReading
        let stderrRead = stderrPipe.fileHandleForReading
        defer {
            try? stdoutRead.close()
            try? stderrRead.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
        }
        for handle in [stdoutRead, stderrRead] {
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
                throw ProcessRunnerError.launchFailed("Unable to configure nonblocking process output.")
            }
        }

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }

        do {
            try process.run()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
        } catch {
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }

        try awaitExit(process, semaphore: semaphore, timeout: timeout) {
            // Limit each drain so a continuously writing child cannot starve the deadline.
            let readStdout = stdoutCapture.drain(from: stdoutRead, maximumChunks: 16)
            let readStderr = stderrCapture.drain(from: stderrRead, maximumChunks: 16)
            return readStdout || readStderr
        }
        // All direct-child writes are now complete. Drain available data, but do not
        // wait for EOF from a descendant that inherited either output descriptor.
        stdoutCapture.drain(from: stdoutRead, maximumChunks: 128)
        stderrCapture.drain(from: stderrRead, maximumChunks: 128)
        return ProcessRunResult(
            exitCode: process.terminationStatus,
            stdout: stdoutCapture.string,
            stderr: stderrCapture.string
        )
    }

    private static func awaitExit(
        _ process: Process,
        semaphore: DispatchSemaphore,
        timeout: TimeInterval?,
        drain: () -> Bool = { false }
    ) throws {
        let deadline = timeout.map { DispatchTime.now() + max(0, $0) }
        while true {
            let readOutput = drain()
            if semaphore.wait(timeout: .now()) == .success { return }
            let cancelled = Task<Never, Never>.isCancelled
            if cancelled || deadline.map({ DispatchTime.now() >= $0 }) == true {
                try terminate(process, semaphore: semaphore)
                if cancelled { throw CancellationError() }
                throw ProcessRunnerError.timedOut(timeout ?? 0)
            }
            if readOutput { continue }
            let nextCheck = DispatchTime.now() + .milliseconds(10)
            if semaphore.wait(timeout: min(deadline ?? nextCheck, nextCheck)) == .success { return }
        }
    }

    private static func terminate(_ process: Process, semaphore: DispatchSemaphore) throws {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        // Foundation creates a separate process group on macOS. Verify that
        // ownership before signalling the group; never signal the caller's group.
        let target = getpgid(pid) == pid ? -pid : pid
        _ = kill(target, SIGTERM)
        let exited = semaphore.wait(timeout: .now() + .milliseconds(500)) == .success
        if target < 0 || (!exited && process.isRunning) {
            _ = kill(target, SIGKILL)
        }
        if !exited && semaphore.wait(timeout: .now() + .seconds(1)) != .success && process.isRunning {
            throw ProcessRunnerError.terminationFailed
        }
    }
}

private final class BoundedOutputCapture {
    private let maximumBytes: Int
    private var data = Data()
    private var buffer = [UInt8](repeating: 0, count: 16_384)

    init(maximumBytes: Int) {
        self.maximumBytes = max(0, maximumBytes)
    }

    @discardableResult
    func drain(from handle: FileHandle, maximumChunks: Int) -> Bool {
        var readOutput = false
        for _ in 0..<maximumChunks {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(handle.fileDescriptor, bytes.baseAddress, bytes.count)
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            readOutput = true
            let remainingBytes = maximumBytes - data.count
            if remainingBytes > 0 {
                data.append(contentsOf: buffer.prefix(min(count, remainingBytes)))
            }
        }
        return readOutput
    }

    var string: String {
        String(decoding: data, as: UTF8.self)
    }
}

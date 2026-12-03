import XCTest
@testable import WoWSiliconSwift

final class ProcessRunnerTests: XCTestCase {
    func testReturnsWithoutWaitingForBackgroundProcessHoldingOutputFilesOpen() throws {
        let start = Date()
        let result = try ProcessRunner.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "printf stdout; printf stderr >&2; sleep 2 &"]
        )

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, "stdout")
        XCTAssertEqual(result.stderr, "stderr")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    func testTimeoutStillTerminatesTheDirectProcess() {
        XCTAssertThrowsError(
            try ProcessRunner.run(
                executablePath: "/bin/sleep",
                arguments: ["2"],
                timeout: 0.05
            )
        ) { error in
            guard case ProcessRunnerError.timedOut = error else {
                return XCTFail("Expected a timeout, got \(error)")
            }
        }
    }

    func testBoundedOutputCapturesBothStreamsInMemory() throws {
        let result = try ProcessRunner.runWithBoundedOutput(
            executablePath: "/bin/sh",
            arguments: ["-c", "printf stdout; printf stderr >&2"]
        )

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, "stdout")
        XCTAssertEqual(result.stderr, "stderr")
    }

    func testBoundedOutputDrainsButDoesNotRetainPastLimit() throws {
        let result = try ProcessRunner.runWithBoundedOutput(
            executablePath: "/usr/bin/printf",
            arguments: [String(repeating: "x", count: 4_096)],
            maximumOutputBytes: 32
        )

        XCTAssertLessThanOrEqual(result.stdout.utf8.count, 32)
    }

    func testBoundedOutputReturnsAfterDirectChildExits() throws {
        let start = DispatchTime.now()
        let result = try ProcessRunner.runWithBoundedOutput(
            executablePath: "/bin/sh",
            arguments: ["-c", "printf stdout; printf stderr >&2; sleep 3 & exit 7"],
            timeout: 1
        )
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertEqual(result.stdout, "stdout")
        XCTAssertEqual(result.stderr, "stderr")
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds, 2_000_000_000)
    }

    func testBoundedTimeoutWithInheritedPipesAndIgnoredTermination() throws {
        let start = DispatchTime.now()
        XCTAssertThrowsError(try ProcessRunner.runWithBoundedOutput(
            executablePath: "/bin/sh",
            arguments: ["-c", "trap '' TERM; sleep 5 & wait"],
            timeout: 0.2
        )) { error in
            guard case ProcessRunnerError.timedOut = error else {
                return XCTFail("Expected timeout, got \(error)")
            }
        }
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds, 3_000_000_000)
    }

    func testBoundedOutputDrainsLargeStreamsAndPreservesExitCode() throws {
        let result = try ProcessRunner.runWithBoundedOutput(
            executablePath: "/bin/sh",
            arguments: ["-c", "head -c 1048576 /dev/zero | tr '\\000' x; head -c 1048576 /dev/zero | tr '\\000' y >&2; exit 9"],
            timeout: 5,
            maximumOutputBytes: 4096
        )
        XCTAssertEqual(result.exitCode, 9)
        XCTAssertEqual(result.stdout, String(repeating: "x", count: 4096))
        XCTAssertEqual(result.stderr, String(repeating: "y", count: 4096))
    }

    func testBoundedOutputRapidCompletionAndLaunchFailure() throws {
        for _ in 0..<20 {
            let result = try ProcessRunner.runWithBoundedOutput(executablePath: "/usr/bin/printf", arguments: ["done"], timeout: 2)
            XCTAssertEqual(result.stdout, "done")
            XCTAssertEqual(result.exitCode, 0)
        }
        XCTAssertThrowsError(try ProcessRunner.runWithBoundedOutput(executablePath: "/nonexistent-wowsilicon-test-executable", timeout: 1)) { error in
            guard case ProcessRunnerError.launchFailed = error else {
                return XCTFail("Expected launch failure, got \(error)")
            }
        }
    }

    func testCancellationStopsRunningProcess() async throws {
        let task = Task.detached {
            try ProcessRunner.runWithBoundedOutput(executablePath: "/bin/sleep", arguments: ["5"])
            return true
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        }
    }

    func testTimeoutStopsDescendantsInOwnedProcessGroup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("child-completed")
        XCTAssertThrowsError(try ProcessRunner.runWithBoundedOutput(
            executablePath: "/bin/sh",
            arguments: ["-c", "trap '' TERM; (sleep 2; printf done > \"$1\") & wait", "fixture", marker.path],
            timeout: 0.2
        )) { error in
            guard case ProcessRunnerError.timedOut = error else {
                return XCTFail("Expected timeout, got \(error)")
            }
        }
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testConcurrentBoundedRunsKeepOutputSeparate() async throws {
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 0..<8 {
                group.addTask {
                    let value = "fixture-\(index)"
                    let result = try ProcessRunner.runWithBoundedOutput(
                        executablePath: "/bin/sh",
                        arguments: ["-c", "printf '%s' \"$1\"; printf '%s' \"$1\" >&2", "fixture", value],
                        timeout: 3
                    )
                    return result.exitCode == 0 && result.stdout == value && result.stderr == value
                }
            }
            for try await matches in group { XCTAssertTrue(matches) }
        }
    }
}

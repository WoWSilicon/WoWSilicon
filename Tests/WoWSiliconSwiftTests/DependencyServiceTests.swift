import XCTest
@testable import WoWSiliconSwift

final class DependencyServiceTests: XCTestCase {
    func testVisualCppTemporaryDirectoriesIsolateOverlappingOperations() throws {
        let fileManager = FileManager.default
        let names = ["vc_redist.x86.exe", "vc_redist.x64.exe", "wowsilicon-vcrun2022-overrides.reg"]
        let outer = try DependencyService.withVisualCppTemporaryDirectory { outer in
            let attributes = try fileManager.attributesOfItem(atPath: outer.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
            for name in names {
                try Data("outer".utf8).write(to: outer.appendingPathComponent(name))
            }
            let inner = try DependencyService.withVisualCppTemporaryDirectory { inner in
                XCTAssertNotEqual(inner, outer)
                for name in names {
                    try Data("inner".utf8).write(to: inner.appendingPathComponent(name))
                    XCTAssertEqual(try Data(contentsOf: outer.appendingPathComponent(name)), Data("outer".utf8))
                }
                return inner
            }
            XCTAssertFalse(fileManager.fileExists(atPath: inner.path))
            for name in names {
                XCTAssertEqual(try Data(contentsOf: outer.appendingPathComponent(name)), Data("outer".utf8))
            }
            return outer
        }
        XCTAssertFalse(fileManager.fileExists(atPath: outer.path))
    }

    func testVisualCppTemporaryDirectoryIsRemovedWhenOperationThrows() throws {
        enum Failure: Error { case installer }
        var directory: URL?
        XCTAssertThrowsError(try DependencyService.withVisualCppTemporaryDirectory { temporary in
            directory = temporary
            try Data("fixture".utf8).write(to: temporary.appendingPathComponent("vc_redist.x86.exe"))
            throw Failure.installer
        } as Void) { error in
            XCTAssertTrue(error is Failure)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(directory).path))
    }

    func testVisualCppTemporaryDirectoryIsRemovedOnCancellation() throws {
        var directory: URL?
        XCTAssertThrowsError(try DependencyService.withVisualCppTemporaryDirectory { temporary in
            directory = temporary
            try Data("fixture".utf8).write(to: temporary.appendingPathComponent("vc_redist.x86.exe"))
            throw CancellationError()
        } as Void) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(directory).path))
    }

    func testRosettaProbeTreatsSuccessfulX86ExecutionAsInstalled() {
        XCTAssertTrue(DependencyService.rosettaProbeIndicatesInstalled(exitCode: 0))
    }

    func testRosettaProbeTreatsFailedX86ExecutionAsMissing() {
        XCTAssertFalse(DependencyService.rosettaProbeIndicatesInstalled(exitCode: 1))
    }

    func testRosettaInstallerUsesAppleSoftwareUpdateCommand() {
        XCTAssertEqual(
            DependencyService.rosettaInstallCommand,
            "/usr/sbin/softwareupdate --install-rosetta"
        )
    }
}

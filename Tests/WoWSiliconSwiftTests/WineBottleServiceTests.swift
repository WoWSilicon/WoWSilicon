import XCTest
@testable import WoWSiliconSwift

final class WineBottleServiceTests: XCTestCase {
    func testDefaultAndCustomBottleLocations() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        XCTAssertEqual(
            WineBottleService.defaultBottleURL(homeDirectory: home).path,
            "/Users/tester/WoWSilicon"
        )
        XCTAssertEqual(
            WineBottleService.currentBottleURL(
                prefs: UserPrefs(wineBottlePath: "/Volumes/Games/MyBottle"),
                homeDirectory: home
            ).path,
            "/Volumes/Games/MyBottle"
        )
    }

    func testLegacyMigrationIsOfferedOnlyBeforeDecisionAndDestinationCreation() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try createBottle(at: WineBottleService.legacyBottleURL(homeDirectory: home))

        XCTAssertTrue(WineBottleService.shouldOfferLegacyMigration(
            prefs: UserPrefs(),
            homeDirectory: home
        ))
        XCTAssertFalse(WineBottleService.shouldOfferLegacyMigration(
            prefs: UserPrefs(wineBottleMigrationAsked: true),
            homeDirectory: home
        ))

        try createBottle(at: WineBottleService.defaultBottleURL(homeDirectory: home))
        XCTAssertFalse(WineBottleService.shouldOfferLegacyMigration(
            prefs: UserPrefs(),
            homeDirectory: home
        ))
    }

    func testMigrationCanReplaceAnEmptyDefaultDirectory() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try createBottle(at: WineBottleService.legacyBottleURL(homeDirectory: home))
        let destination = WineBottleService.defaultBottleURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        XCTAssertTrue(WineBottleService.shouldOfferLegacyMigration(
            prefs: UserPrefs(),
            homeDirectory: home
        ))
        XCTAssertTrue(WineBottleService.isWineBottle(
            at: try WineBottleService.copyLegacyBottle(homeDirectory: home)
        ))
    }

    func testMigrationCopiesBottleAndKeepsLegacyBottle() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let legacy = WineBottleService.legacyBottleURL(homeDirectory: home)
        try createBottle(at: legacy)
        try Data("content".utf8).write(to: legacy.appendingPathComponent("drive_c/example.txt"))

        let destination = try WineBottleService.copyLegacyBottle(homeDirectory: home)

        XCTAssertTrue(WineBottleService.isWineBottle(at: legacy))
        XCTAssertTrue(WineBottleService.isWineBottle(at: destination))
        XCTAssertEqual(
            try String(contentsOf: destination.appendingPathComponent("drive_c/example.txt"), encoding: .utf8),
            "content"
        )
    }

    func testMigrationPreservesDestinationPopulatedDuringCopy() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let legacy = WineBottleService.legacyBottleURL(homeDirectory: home)
        let destination = WineBottleService.defaultBottleURL(homeDirectory: home)
        try createBottle(at: legacy)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let marker = destination.appendingPathComponent("new-file.txt")
        let manager = DestinationPopulatingFileManager(marker: marker)

        XCTAssertThrowsError(try WineBottleService.copyLegacyBottle(
            homeDirectory: home, fileManager: manager
        )) { error in
            guard case WineBottleServiceError.destinationAlreadyExists = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "new data")
        XCTAssertTrue(WineBottleService.isWineBottle(at: legacy))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: home.path)
            .contains { $0.hasPrefix(".WoWSilicon-migration-") })
    }

    func testMigrationPreservesSymlinkCreatedDuringCopy() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let legacy = WineBottleService.legacyBottleURL(homeDirectory: home)
        let destination = WineBottleService.defaultBottleURL(homeDirectory: home)
        let target = home.appendingPathComponent("other", isDirectory: true)
        try createBottle(at: legacy)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let marker = target.appendingPathComponent("marker")
        try Data("preserved".utf8).write(to: marker)
        let manager = DestinationLinkingFileManager(destination: destination, target: target)

        XCTAssertThrowsError(try WineBottleService.copyLegacyBottle(
            homeDirectory: home, fileManager: manager
        )) { error in
            guard case WineBottleServiceError.destinationAlreadyExists = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: destination.path), target.path)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "preserved")
        XCTAssertTrue(WineBottleService.isWineBottle(at: legacy))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: home.path)
            .contains { $0.hasPrefix(".WoWSilicon-migration-") })
    }

    func testSelectionRejectsHomeAndUnrelatedNonemptyDirectory() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertThrowsError(try WineBottleService.validateSelectedBottleURL(
            home,
            homeDirectory: home
        ))

        let unrelated = home.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        try Data().write(to: unrelated.appendingPathComponent("important.txt"))
        XCTAssertThrowsError(try WineBottleService.validateSelectedBottleURL(
            unrelated,
            homeDirectory: home
        ))
    }

    func testExternalUserProfileMigrationCopiesDataIntoBottleAndKeepsSource() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let bottle = WineBottleService.defaultBottleURL(homeDirectory: home)
        let users = bottle.appendingPathComponent("drive_c/users", isDirectory: true)
        let externalProfile = home.appendingPathComponent("Wine", isDirectory: true)
        let bottleProfile = users.appendingPathComponent("tester", isDirectory: true)

        try FileManager.default.createDirectory(at: users, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: externalProfile.appendingPathComponent("AppData", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("settings".utf8).write(
            to: externalProfile.appendingPathComponent("AppData/settings.txt")
        )
        try FileManager.default.createSymbolicLink(
            at: bottleProfile,
            withDestinationURL: externalProfile
        )

        XCTAssertTrue(try WineBottleService.migrateExternalUserProfileIfNeeded(
            bottleURL: bottle,
            homeDirectory: home
        ))
        XCTAssertNotEqual(
            try FileManager.default.attributesOfItem(atPath: bottleProfile.path)[.type] as? FileAttributeType,
            .typeSymbolicLink
        )
        XCTAssertEqual(
            try String(contentsOf: bottleProfile.appendingPathComponent("AppData/settings.txt"), encoding: .utf8),
            "settings"
        )
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: externalProfile.appendingPathComponent("AppData/settings.txt").path
        ))
        XCTAssertFalse(try WineBottleService.migrateExternalUserProfileIfNeeded(
            bottleURL: bottle,
            homeDirectory: home
        ))
    }

    func testExternalUserProfileMigrationIgnoresOtherSymlinks() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let bottle = WineBottleService.defaultBottleURL(homeDirectory: home)
        let users = bottle.appendingPathComponent("drive_c/users", isDirectory: true)
        let otherProfile = home.appendingPathComponent("OtherProfile", isDirectory: true)
        let bottleProfile = users.appendingPathComponent("tester", isDirectory: true)

        try FileManager.default.createDirectory(at: users, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherProfile, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bottleProfile, withDestinationURL: otherProfile)

        XCTAssertFalse(try WineBottleService.migrateExternalUserProfileIfNeeded(
            bottleURL: bottle,
            homeDirectory: home
        ))
        XCTAssertTrue(try bottleProfile.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink ?? false)
    }

    func testExternalUserProfileMigrationRetriesAfterCopyFailure() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let bottle = WineBottleService.defaultBottleURL(homeDirectory: home)
        let users = bottle.appendingPathComponent("drive_c/users", isDirectory: true)
        let externalProfile = home.appendingPathComponent("Wine", isDirectory: true)
        let bottleProfile = users.appendingPathComponent("tester", isDirectory: true)
        try FileManager.default.createDirectory(at: users, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalProfile, withIntermediateDirectories: true)
        try Data("settings".utf8).write(to: externalProfile.appendingPathComponent("settings.txt"))
        try FileManager.default.createSymbolicLink(at: bottleProfile, withDestinationURL: externalProfile)
        let fileManager = OneShotCopyFailureFileManager()

        XCTAssertThrowsError(try WineBottleService.migrateExternalUserProfileIfNeeded(
            bottleURL: bottle,
            homeDirectory: home,
            fileManager: fileManager
        ))
        XCTAssertTrue(try bottleProfile.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink ?? false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalProfile.appendingPathComponent("settings.txt").path))

        XCTAssertTrue(try WineBottleService.migrateExternalUserProfileIfNeeded(
            bottleURL: bottle,
            homeDirectory: home,
            fileManager: fileManager
        ))
        XCTAssertNotEqual(
            try FileManager.default.attributesOfItem(atPath: bottleProfile.path)[.type] as? FileAttributeType,
            .typeSymbolicLink
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: bottleProfile.appendingPathComponent("settings.txt").path))
    }

    func testExternalUserProfileMigrationRemovesInterruptedTemporaryCopy() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let bottle = WineBottleService.defaultBottleURL(homeDirectory: home)
        let users = bottle.appendingPathComponent("drive_c/users", isDirectory: true)
        let externalProfile = home.appendingPathComponent("Wine", isDirectory: true)
        let bottleProfile = users.appendingPathComponent("tester", isDirectory: true)
        let staleTemporary = users.appendingPathComponent(
            ".tester-WoWSilicon-migration-interrupted",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: users, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalProfile, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staleTemporary, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: staleTemporary.appendingPathComponent("partial.txt"))
        try FileManager.default.createSymbolicLink(at: bottleProfile, withDestinationURL: externalProfile)

        XCTAssertTrue(try WineBottleService.migrateExternalUserProfileIfNeeded(
            bottleURL: bottle,
            homeDirectory: home
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleTemporary.path))
    }

    func testExternalUserProfileMigrationHonorsCancellationBeforeCopying() async throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let bottle = WineBottleService.defaultBottleURL(homeDirectory: home)
        let users = bottle.appendingPathComponent("drive_c/users", isDirectory: true)
        let externalProfile = home.appendingPathComponent("Wine", isDirectory: true)
        let bottleProfile = users.appendingPathComponent("tester", isDirectory: true)
        try FileManager.default.createDirectory(at: users, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalProfile, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bottleProfile, withDestinationURL: externalProfile)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try WineBottleService.migrateExternalUserProfileIfNeeded(
                bottleURL: bottle,
                homeDirectory: home
            )
        }

        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertTrue(try bottleProfile.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink ?? false)
        } catch {
            XCTFail("Expected cancellation, got \(error)")
        }
    }

    private func temporaryHome() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("WoWSiliconBottleTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func createBottle(at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("drive_c", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("registry".utf8).write(to: url.appendingPathComponent("system.reg"))
    }
}

private final class DestinationLinkingFileManager: FileManager, @unchecked Sendable {
    let destination: URL
    let target: URL

    init(destination: URL, target: URL) {
        self.destination = destination
        self.target = target
        super.init()
    }

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        try super.copyItem(at: srcURL, to: dstURL)
        try createSymbolicLink(at: destination, withDestinationURL: target)
    }
}

private final class DestinationPopulatingFileManager: FileManager, @unchecked Sendable {
    let marker: URL

    init(marker: URL) {
        self.marker = marker
        super.init()
    }

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        try super.copyItem(at: srcURL, to: dstURL)
        try Data("new data".utf8).write(to: marker)
    }
}

private final class OneShotCopyFailureFileManager: FileManager, @unchecked Sendable {
    private var shouldFail = true

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        if shouldFail {
            shouldFail = false
            throw NSError(
                domain: "WoWSiliconTests",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "simulated copy failure"]
            )
        }
        try super.copyItem(at: srcURL, to: dstURL)
    }
}

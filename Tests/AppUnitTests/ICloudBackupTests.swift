import XCTest
@testable import AppTestHost

final class ICloudBackupTests: XCTestCase {
    func testBackupFileNames() {
        XCTAssertTrue(BackupFile.isBackupFileName("2026-12.json.gz"))
        // A file in iCloud that is not downloaded to this device
        XCTAssertTrue(BackupFile.isBackupFileName(".2026-01.json.gz.icloud"))
        XCTAssertFalse(BackupFile.isBackupFileName(".DS_Store"))
        XCTAssertFalse(BackupFile.isBackupFileName("wherebook-2026-12-08.json"))
        XCTAssertFalse(BackupFile.isBackupFileName("2026-12.json.gz.tmp"))
        XCTAssertFalse(BackupFile.isBackupFileName("2026-12.json.gz.icloud"))
    }

    func testContainerMatchesEntitlements() throws {
        // The identifier in the code, the entitlements and Info.plist must agree, or the container is never found
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let entitlements = try String(contentsOf: root.appendingPathComponent("Apps/LocationLogApp/LocationLogApp.entitlements"), encoding: .utf8)
        let info = try String(contentsOf: root.appendingPathComponent("Apps/LocationLogApp/Info.plist"), encoding: .utf8)
        XCTAssertTrue(entitlements.contains("<string>\(ICloudBackupStore.containerIdentifier)</string>"))
        XCTAssertTrue(info.contains("<key>\(ICloudBackupStore.containerIdentifier)</key>"))
    }
}

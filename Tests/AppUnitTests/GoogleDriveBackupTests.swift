import XCTest
@testable import AppTestHost

/// Signing in to Google (the parts that need no network) and the Drive request building
final class GoogleAuthTests: XCTestCase {
    /// Checked against an independent implementation (Python hashlib + base64.urlsafe_b64encode)
    func testCodeChallengeIsBase64URLOfSHA256() {
        XCTAssertEqual(
            GoogleAuth.codeChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWa4rLyU"),
            "Gczr9u9yNOVHNkJ-5SBH73npcf3kKFE1gm8HdmLkrQU"
        )
    }

    func testRandomStringsAreURLSafeAndLongEnough() {
        let verifier = GoogleAuth.randomURLSafeString(byteCount: 32)
        // PKCE requires 43 to 128 characters from [A-Za-z0-9-._~]
        XCTAssertEqual(verifier.count, 43)
        XCTAssertNil(verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
        XCTAssertNotEqual(verifier, GoogleAuth.randomURLSafeString(byteCount: 32))
    }

    func testRedirectUsesTheReversedClientID() {
        XCTAssertEqual(GoogleAuth.callbackScheme, "com.googleusercontent.apps.725205403751-n8a9jdkals28qjvt63ip7tthadakgqdu")
        XCTAssertEqual(GoogleAuth.redirectURI, "com.googleusercontent.apps.725205403751-n8a9jdkals28qjvt63ip7tthadakgqdu:/oauth2redirect")
    }

    func testRequestAsksOnlyForDriveFileWithPKCE() throws {
        let request = GoogleAuth.makeRequest()
        let items = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(request.url.host, "accounts.google.com")
        XCTAssertEqual(value("scope"), "https://www.googleapis.com/auth/drive.file")
        XCTAssertEqual(value("response_type"), "code")
        XCTAssertEqual(value("code_challenge_method"), "S256")
        XCTAssertEqual(value("code_challenge"), GoogleAuth.codeChallenge(for: request.verifier))
        XCTAssertEqual(value("state"), request.state)
        XCTAssertEqual(value("redirect_uri"), GoogleAuth.redirectURI)
    }

    func testCallbackGivesTheCodeOnlyWithTheRightState() throws {
        let base = "\(GoogleAuth.redirectURI)?"
        XCTAssertEqual(try GoogleAuth.authorizationCode(from: URL(string: base + "state=abc&code=4/xyz")!, expectedState: "abc"), "4/xyz")
        XCTAssertThrowsError(try GoogleAuth.authorizationCode(from: URL(string: base + "state=other&code=4/xyz")!, expectedState: "abc"))
        XCTAssertThrowsError(try GoogleAuth.authorizationCode(from: URL(string: base + "state=abc")!, expectedState: "abc"))
        XCTAssertThrowsError(try GoogleAuth.authorizationCode(from: URL(string: base + "error=access_denied&state=abc")!, expectedState: "abc")) {
            guard case GoogleAuth.AuthError.cancelled = $0 else { return XCTFail("expected cancelled, got \($0)") }
        }
    }

    func testFormBodyPercentEncodesValues() {
        let body = String(decoding: GoogleAuth.formBody(["b": "a b/c", "a": "x+y=z&"]), as: UTF8.self)
        XCTAssertEqual(body, "a=x%2By%3Dz%26&b=a%20b%2Fc")
    }

    func testDriveQueryEscaping() {
        XCTAssertEqual(GoogleDriveClient.escape("it's"), "it\\'s")
        XCTAssertEqual(GoogleDriveClient.escape("a\\b"), "a\\\\b")
    }

    func testMultipartBodyLayout() {
        let body = GoogleDriveClient.multipartBody(
            metadata: Data("{\"name\":\"x\"}".utf8), data: Data("DATA".utf8), mimeType: "application/gzip", boundary: "B"
        )
        XCTAssertEqual(
            String(decoding: body, as: UTF8.self),
            "--B\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{\"name\":\"x\"}\r\n--B\r\nContent-Type: application/gzip\r\n\r\nDATA\r\n--B--\r\n"
        )
    }
}

/// Splitting the records into monthly backup files
final class BackupMonthTests: LocationStoreTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testFileNamesAndNeighbours() {
        XCTAssertEqual(BackupMonth(year: 2026, month: 3).fileName, "2026-03.json.gz")
        XCTAssertEqual(BackupMonth(year: 2026, month: 1).previous, BackupMonth(year: 2025, month: 12))
        XCTAssertEqual(BackupMonth(year: 2025, month: 12).next, BackupMonth(year: 2026, month: 1))
        XCTAssertEqual(BackupMonth(containing: date(2026, 12, 31, 23), calendar: utc), BackupMonth(year: 2026, month: 12))
    }

    /// Months are split in UTC wherever the iPhone is: 2026-01-01 08:59 in Japan is still December
    func testMonthsAreSplitInUTC() {
        XCTAssertEqual(BackupMonth.calendar.timeZone.secondsFromGMT(), 0)
        let newYearMorningInJapan = date(2025, 12, 31, 23)
        XCTAssertEqual(BackupMonth(containing: newYearMorningInJapan), BackupMonth(year: 2025, month: 12))
        XCTAssertEqual(BackupMonth(year: 2026, month: 1).start(), date(2026, 1, 1))
        XCTAssertEqual(
            CloudBackupService.monthsToSend(oldest: nil, now: date(2026, 1, 1), sendEverything: false),
            [BackupMonth(year: 2025, month: 12), BackupMonth(year: 2026, month: 1)]
        )
    }

    /// The first run after the change from local months sends every month again, once
    func testChangeToUTCMonthsSendsEveryMonthAgainOnce() {
        let storage = SettingsStorage(prefix: "cloudBackupTest")
        defer {
            storage.set(nil, "completeFolderID")
            storage.set(nil, "monthBoundary")
        }
        storage.set("folder", "completeFolderID")
        XCTAssertTrue(CloudBackupService.migrateMonthBoundary(storage: storage))
        XCTAssertNil(storage.string("completeFolderID"))
        storage.set("folder", "completeFolderID")
        XCTAssertFalse(CloudBackupService.migrateMonthBoundary(storage: storage))
        XCTAssertEqual(storage.string("completeFolderID"), "folder")
    }

    func testUsualRunSendsThisMonthAndLastMonth() {
        let months = CloudBackupService.monthsToSend(
            oldest: date(2024, 5, 1), now: date(2026, 1, 15), sendEverything: false, calendar: utc
        )
        XCTAssertEqual(months, [BackupMonth(year: 2025, month: 12), BackupMonth(year: 2026, month: 1)])
    }

    /// After months without a successful run (signed out, backup off), every month since the last success is sent
    func testRunAfterALongPauseSendsEveryMonthSinceTheLastSuccess() {
        let months = CloudBackupService.monthsToSend(
            oldest: date(2024, 5, 1), now: date(2026, 1, 15), sendEverything: false,
            lastSuccess: date(2025, 9, 20), calendar: utc
        )
        XCTAssertEqual(
            months.map(\.fileName),
            ["2025-09.json.gz", "2025-10.json.gz", "2025-11.json.gz", "2025-12.json.gz", "2026-01.json.gz"]
        )
        // A recent success changes nothing, and months before the oldest record are not sent
        XCTAssertEqual(
            CloudBackupService.monthsToSend(
                oldest: date(2024, 5, 1), now: date(2026, 1, 15), sendEverything: false,
                lastSuccess: date(2026, 1, 14), calendar: utc
            ),
            [BackupMonth(year: 2025, month: 12), BackupMonth(year: 2026, month: 1)]
        )
        XCTAssertEqual(
            CloudBackupService.monthsToSend(
                oldest: date(2025, 11, 3), now: date(2026, 1, 15), sendEverything: false,
                lastSuccess: date(2025, 6, 1), calendar: utc
            ).first,
            BackupMonth(year: 2025, month: 11)
        )
    }

    /// An import can add points to old months, so it clears the mark that every month has been sent
    func testMarkIncompleteClearsTheCompleteMark() {
        let storage = SettingsStorage(prefix: "cloudBackup")
        let saved = storage.string("completeFolderID")
        defer { storage.set(saved, "completeFolderID") }
        storage.set("folder", "completeFolderID")
        CloudBackupService.markIncomplete()
        XCTAssertNil(storage.string("completeFolderID"))
    }

    /// The file at the destination is read before it is replaced, unless it is exactly what this iPhone last sent
    func testFileIsMergedUnlessItIsTheOneLastSent() {
        let sent = CloudBackupService.sha256Hex(Data("abc".utf8))
        XCTAssertEqual(sent, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertFalse(CloudBackupService.needsMerge(remoteChecksum: sent, sentChecksum: sent))
        XCTAssertFalse(CloudBackupService.needsMerge(remoteChecksum: sent.uppercased(), sentChecksum: sent))
        // Another device wrote it, nothing was sent from here yet, or Drive gave no checksum
        XCTAssertTrue(CloudBackupService.needsMerge(remoteChecksum: "00", sentChecksum: sent))
        XCTAssertTrue(CloudBackupService.needsMerge(remoteChecksum: sent, sentChecksum: nil))
        XCTAssertTrue(CloudBackupService.needsMerge(remoteChecksum: nil, sentChecksum: sent))
    }

    /// What was sent is remembered per place: another folder starts with nothing known
    func testSentFilesAreRememberedPerPlace() {
        let storage = SettingsStorage(prefix: "cloudBackupTest")
        defer {
            storage.set(nil, "sentFiles")
            storage.set(nil, "sentFilesPlace")
        }
        var sent = SentFiles(storage: storage, place: "folderA")
        XCTAssertNil(sent.checksum(of: "2026-01.json.gz"))
        sent.setChecksum("aa", of: "2026-01.json.gz")
        XCTAssertEqual(SentFiles(storage: storage, place: "folderA").checksum(of: "2026-01.json.gz"), "aa")
        XCTAssertNil(SentFiles(storage: storage, place: "folderB").checksum(of: "2026-01.json.gz"))
    }

    func testFirstRunToAFolderSendsEveryMonth() {
        let months = CloudBackupService.monthsToSend(
            oldest: date(2025, 11, 20), now: date(2026, 1, 15), sendEverything: true, calendar: utc
        )
        XCTAssertEqual(months.map(\.fileName), ["2025-11.json.gz", "2025-12.json.gz", "2026-01.json.gz"])
        // With no records yet, still the usual two months (both empty, so nothing is uploaded)
        XCTAssertEqual(
            CloudBackupService.monthsToSend(oldest: nil, now: date(2026, 1, 15), sendEverything: true, calendar: utc).count, 2
        )
    }

    /// A month's file holds exactly the points of that month and reads back as an ordinary backup
    func testMonthlyBackupHoldsOnlyThatMonth() throws {
        for (day, hour) in [(31, 23), (1, 0), (15, 12)] {
            let month = day == 31 ? 12 : 1
            let year = day == 31 ? 2025 : 2026
            store.modelContext.insert(LocationPoint(
                timestamp: date(year, month, day, hour), latitude: 43, longitude: 141, accuracy: 10, recordedInBackground: false
            ))
        }
        store.modelContext.insert(LocationPoint(
            timestamp: date(2026, 2, 1), latitude: 43, longitude: 141, accuracy: 10, recordedInBackground: true
        ))
        try store.modelContext.save()

        let january = try LocationBackup.make(from: store.modelContext, month: BackupMonth(year: 2026, month: 1), calendar: utc)
        XCTAssertEqual(january.points.map(\.t), [date(2026, 1, 1).timeIntervalSince1970, date(2026, 1, 15, 12).timeIntervalSince1970])
        let read = try LocationBackup(fileData: january.fileData())
        XCTAssertEqual(read.points.count, 2)
    }
}

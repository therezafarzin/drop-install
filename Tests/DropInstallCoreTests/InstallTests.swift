import XCTest
@testable import DropInstallCore

final class InstallTests: XCTestCase {
    func coordinator(home: URL, valid: Bool = true, running: Bool = false) -> InstallationCoordinator {
        InstallationCoordinator(verifier: StubVerifier(structureValid: valid), home: home, isRunning: { _ in running })
    }

    func testFreshInstallVerifies() async throws {
        let home = try makeTempDir(), src = try makeTempDir(); defer { [home, src].forEach { try? FileManager.default.removeItem(at: $0) } }
        let app = try makeFakeApp(in: src)
        let dest = home.appendingPathComponent("Applications")
        let out = try await coordinator(home: home).install(app: app, options: AppInstallOptions(destination: dest, sourceName: "Fake.zip"), log: OperationLog())
        XCTAssertTrue(out.verification.passed)
        XCTAssertEqual(out.app.bundleID, "com.example.fake")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("Fake.app/Contents/Info.plist").path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dest.path).allSatisfy { !$0.hasPrefix(".DropInstall") }, "staging left behind")
    }

    func testExistingApplicationConflictRequiresConfirmation() async throws {
        let home = try makeTempDir(), src = try makeTempDir(); defer { [home, src].forEach { try? FileManager.default.removeItem(at: $0) } }
        let dest = home.appendingPathComponent("Applications")
        try makeFakeApp(in: dest, marker: "old")
        let app = try makeFakeApp(in: src, marker: "new")
        do { _ = try await coordinator(home: home).install(app: app, options: AppInstallOptions(destination: dest, sourceName: "x"), log: OperationLog()); XCTFail() }
        catch InstallError.existingApplicationConflict {}
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("Fake.app/Contents/marker.txt")), "old")   // untouched
    }

    func testReplaceSucceedsAndRemovesBackup() async throws {
        let home = try makeTempDir(), src = try makeTempDir(); defer { [home, src].forEach { try? FileManager.default.removeItem(at: $0) } }
        let dest = home.appendingPathComponent("Applications")
        try makeFakeApp(in: dest, marker: "old")
        let app = try makeFakeApp(in: src, marker: "new")
        _ = try await coordinator(home: home).install(app: app, options: AppInstallOptions(destination: dest, replaceExisting: true, sourceName: "x"), log: OperationLog())
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("Fake.app/Contents/marker.txt")), "new")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), ["Fake.app"])
    }

    func testRollbackRestoresPreviousVersionWhenVerificationFails() async throws {
        let home = try makeTempDir(), src = try makeTempDir(); defer { [home, src].forEach { try? FileManager.default.removeItem(at: $0) } }
        let dest = home.appendingPathComponent("Applications")
        try makeFakeApp(in: dest, marker: "old")
        let app = try makeFakeApp(in: src, marker: "new")
        // Source check passes (signature valid), then the post-install check fails for the same stub: use a verifier that flips.
        final class Flip: SignatureVerifying, @unchecked Sendable {
            var calls = 0; let lock = NSLock()
            func verifyApp(_ url: URL) async -> SignatureReport {
                lock.lock(); calls += 1; let n = calls; lock.unlock()
                return SignatureReport(isSigned: true, structureValid: n == 1, details: "")
            }
            func verifyPackage(_ url: URL) async -> SignatureReport { await verifyApp(url) }
        }
        let c = InstallationCoordinator(verifier: Flip(), home: home, isRunning: { _ in false })
        do { _ = try await c.install(app: app, options: AppInstallOptions(destination: dest, replaceExisting: true, sourceName: "x"), log: OperationLog()); XCTFail() }
        catch InstallError.verificationFailed {}
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("Fake.app/Contents/marker.txt")), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dest.path), ["Fake.app"], "backup/staging folders must be cleaned")
    }

    func testRollbackManagerRoundTrip() throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let app = try makeFakeApp(in: dir, marker: "orig")
        let m = RollbackManager(); let b = try m.backup(app)
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.path))
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)   // a half-installed replacement
        try m.restore(b)
        XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("Contents/marker.txt")), "orig")
    }

    func testRunningAppIsNeverReplaced() async throws {
        let home = try makeTempDir(), src = try makeTempDir(); defer { [home, src].forEach { try? FileManager.default.removeItem(at: $0) } }
        let dest = home.appendingPathComponent("Applications")
        try makeFakeApp(in: dest, marker: "old")
        let app = try makeFakeApp(in: src, marker: "new")
        do { _ = try await coordinator(home: home, running: true).install(app: app, options: AppInstallOptions(destination: dest, replaceExisting: true, sourceName: "x"), log: OperationLog()); XCTFail() }
        catch InstallError.applicationRunning {}
    }

    func testInvalidSignatureAndBadDestinationAreRejected() async throws {
        let home = try makeTempDir(), src = try makeTempDir(); defer { [home, src].forEach { try? FileManager.default.removeItem(at: $0) } }
        let app = try makeFakeApp(in: src)
        do { _ = try await coordinator(home: home, valid: false).install(app: app, options: AppInstallOptions(destination: home.appendingPathComponent("Applications"), sourceName: "x"), log: OperationLog()); XCTFail() }
        catch InstallError.signatureInvalid {}
        do { _ = try await coordinator(home: home).install(app: app, options: AppInstallOptions(destination: URL(fileURLWithPath: "/System/Applications"), sourceName: "x"), log: OperationLog()); XCTFail() }
        catch InstallError.destinationRejected {}
        XCTAssertThrowsError(try AppInspector.metadata(of: src))   // not a bundle
    }

    func testFindsExistingBundleIdentifier() throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try makeFakeApp(in: dir, bundleID: "com.x.y")
        XCTAssertEqual(AppInspector.findExisting(bundleID: "com.x.y", in: [dir]).count, 1)
        XCTAssertTrue(AppInspector.findExisting(bundleID: "com.other", in: [dir]).isEmpty)
    }
}

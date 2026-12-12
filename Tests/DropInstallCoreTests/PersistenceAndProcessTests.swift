import XCTest
@testable import DropInstallCore

final class PersistenceAndProcessTests: XCTestCase {
    func testHistoryPersistsAcrossInstancesAndFilters() async throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let s1 = InstallationHistoryStore(directory: dir)
        try await s1.add(HistoryEntry(sourceName: "Alpha.dmg", fileKind: .dmg, operationType: "Install application", buildResult: .notRun, installResult: .success, outcome: .success, duration: 2))
        try await s1.add(HistoryEntry(sourceName: "Beta", projectKind: .xcodeProject, fileKind: .directory, operationType: "Build and install", buildResult: .failed, installResult: .notRun, outcome: .failed, duration: 9, errors: ["boom"]))
        let s2 = InstallationHistoryStore(directory: dir)
        let all = await s2.all()
        XCTAssertEqual(all.count, 2)
        let failed = await s2.search("", outcome: .failed); XCTAssertEqual(failed.map(\.sourceName), ["Beta"])
        let q = await s2.search("alph"); XCTAssertEqual(q.count, 1)
        try await s2.clear(); let n = await InstallationHistoryStore(directory: dir).all().count; XCTAssertEqual(n, 0)
    }

    func testLibraryOnlyRemovesManagedAppsWithConfirmation() async throws {
        let dir = try makeTempDir(), lib = try makeTempDir(); defer { [dir, lib].forEach { try? FileManager.default.removeItem(at: $0) } }
        let app = try makeFakeApp(in: dir)
        let m = ApplicationLibraryManager(directory: lib)
        let rec = InstalledApp(id: UUID(), name: "Fake", bundleID: "com.example.fake", version: "1.0", build: nil, path: app, installedAt: Date(), sourceName: "x", architectures: [], reportID: nil, signatureSummary: nil)
        try await m.add(rec)
        do { try await m.removeFromDisk(id: rec.id, confirmed: false); XCTFail() } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
        do { try await m.removeFromDisk(id: UUID(), confirmed: true); XCTFail() } catch {}   // not managed
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
        try await m.removeFromDisk(id: rec.id, confirmed: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.path))
        let remaining = await ApplicationLibraryManager(directory: lib).all().count; XCTAssertEqual(remaining, 0)
    }

    func testReportRoundTripAndRedaction() throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let log = OperationLog(); log.append("api_key=SUPERSECRET123 building…")
        let r = OperationReport(id: UUID(), createdAt: Date(), sourceName: "X.zip", fileKind: .zip, projectKind: .xcodeProject, operationType: "Build and install",
            outcome: .failed, duration: 3, macOSVersion: "15", hostArchitecture: .arm64, xcodeVersion: nil, swiftVersion: nil, dependencies: [], projectInfo: [],
            commands: [CommandRecord(executable: "/usr/bin/xcodebuild", arguments: ["build"], exitCode: 65, startedAt: Date(), duration: 1)],
            log: log.fullText, signature: nil, verification: VerificationResult(checks: [.init("Bundle exists", false, "missing")]),
            findings: [], warnings: [], errors: ["failed"], installedAppPath: nil)
        let gen = ReportGenerator(directory: dir)
        let url = try gen.write(r)
        let back = try ReportGenerator.load(url)
        XCTAssertEqual(back.commands.first?.exitCode, 65)
        XCTAssertFalse(back.log.contains("SUPERSECRET123"))
        XCTAssertFalse(back.verification!.passed)
        XCTAssertTrue(gen.text(r).contains("NOT PASSED"))
    }

    func testProcessRunnerCapturesOutputAndSanitizesEnvironment() async throws {
        setenv("DROPINSTALL_SECRET_TEST", "leak", 1)
        let r = try await ProcessRunner.run("/usr/bin/env", [])
        XCTAssertTrue(r.succeeded); XCTAssertFalse(r.stdout.contains("DROPINSTALL_SECRET_TEST"))
        let e = try await ProcessRunner.run("/bin/echo", ["a b", "$HOME"])
        XCTAssertEqual(e.stdout, "a b $HOME\n", "arguments must not be shell-expanded")
    }

    func testProcessTimeoutAndCancellation() async throws {
        let t = try await ProcessRunner.run("/bin/sleep", ["30"], timeout: 0.5)
        XCTAssertTrue(t.timedOut)
        let started = Date()
        let task = Task { try await ProcessRunner.run("/bin/sleep", ["30"], timeout: 60) }
        try await Task.sleep(nanoseconds: 400_000_000)
        task.cancel()
        let r = try await task.value
        XCTAssertTrue(r.cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testMissingExecutableFailsCleanly() async {
        do { _ = try await ProcessRunner.run("/no/such/tool"); XCTFail() } catch InstallError.commandFailed(_, let code) { XCTAssertEqual(code, 127) } catch { XCTFail("\(error)") }
    }

    #if os(macOS)
    func testZipExtractionRejectsTraversalArchive() async throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let zip = dir.appendingPathComponent("evil.zip")
        let py = "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('../../escaped.txt','x'); z.writestr('ok.txt','y'); z.close()"
        let mk = try await ProcessRunner.run("/usr/bin/python3", ["-c", py, zip.path]); XCTAssertTrue(mk.succeeded)
        let dest = dir.appendingPathComponent("out")
        do { try await ArchiveInspector.extract(archive: zip, kind: .zip, to: dest, log: OperationLog()); XCTFail() }
        catch InstallError.maliciousArchive {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("escaped.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path), "nothing may be extracted")
    }

    func testZipExtractionOfBenignArchiveAndDetection() async throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src"); try makeFakeApp(in: src)
        let zip = dir.appendingPathComponent("ok.zip")
        let z = try await ProcessRunner.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", src.appendingPathComponent("Fake.app").path, zip.path]); XCTAssertTrue(z.succeeded)
        let dest = dir.appendingPathComponent("out")
        try await ArchiveInspector.extract(archive: zip, kind: .zip, to: dest, log: OperationLog())
        XCTAssertEqual(ProjectDetector.scan(root: dest).appBundles.map(\.lastPathComponent), ["Fake.app"])
    }
    #endif
}

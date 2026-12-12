import XCTest
@testable import DropInstallCore

final class SecurityTests: XCTestCase {
    func testSafeRelativePaths() {
        XCTAssertTrue(PathSafety.isSafeRelativePath("MyApp.app/Contents/Info.plist"))
        XCTAssertTrue(PathSafety.isSafeRelativePath("a/./b.txt"))
        XCTAssertFalse(PathSafety.isSafeRelativePath("../evil"))
        XCTAssertFalse(PathSafety.isSafeRelativePath("a/../../evil"))
        XCTAssertFalse(PathSafety.isSafeRelativePath("a/../b"))
        XCTAssertFalse(PathSafety.isSafeRelativePath("/etc/passwd"))
        XCTAssertFalse(PathSafety.isSafeRelativePath("~/x"))
        XCTAssertFalse(PathSafety.isSafeRelativePath("C:\\Windows\\x"))
        XCTAssertFalse(PathSafety.isSafeRelativePath("a\\..\\..\\b"))
        XCTAssertFalse(PathSafety.isSafeRelativePath(""))
        XCTAssertFalse(PathSafety.isSafeRelativePath("a\0b"))
    }

    func testMaliciousEntryListIsCritical() {
        let f = ArchiveInspector.validate(entries: ["ok/file", "../../.ssh/authorized_keys", "/Library/x"])
        XCTAssertEqual(f.filter { $0.severity == .critical }.count, 2)
        XCTAssertTrue(ArchiveInspector.validate(entries: ["ok/file", "dir/"]).isEmpty)
    }

    func testNestedArchiveDetection() {
        let n = ArchiveInspector.nestedArchives(in: ["a/b.zip", "App.app/Contents/Resources/data.zip", "readme.txt", "x.dmg"])
        XCTAssertEqual(Set(n), ["a/b.zip", "x.dmg"])
    }

    func testSymlinkEscapeDetected() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("d"), withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("d/file"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("good").path, withDestinationPath: "d/file")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("d/bad").path, withDestinationPath: "../../../../etc/passwd")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("abs").path, withDestinationPath: "/Applications")
        let f = PathSafety.validateSymlinks(in: root)
        XCTAssertEqual(f.filter { $0.severity == .critical }.count, 1)
        XCTAssertEqual(f.filter { $0.severity == .warning }.count, 1)
    }

    func testContainment() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(PathSafety.isContained(root.appendingPathComponent("a/b"), in: root))
        XCTAssertFalse(PathSafety.isContained(root.deletingLastPathComponent(), in: root))
        XCTAssertFalse(PathSafety.isContained(URL(fileURLWithPath: root.path + "-sibling"), in: root))
    }

    func testDestinationValidation() throws {
        let home = try makeTempDir(); defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertThrowsError(try InstallDestination.validate(URL(fileURLWithPath: "/System/Applications"), home: home))
        XCTAssertThrowsError(try InstallDestination.validate(URL(fileURLWithPath: "/usr/local/bin"), home: home))
        XCTAssertThrowsError(try InstallDestination.validate(URL(fileURLWithPath: "/tmp/elsewhere"), home: home))
        XCTAssertThrowsError(try InstallDestination.validate(home, home: home))
        let info = try InstallDestination.validate(home.appendingPathComponent("Applications"), home: home)
        XCTAssertTrue(info.needsCreation)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Applications"), withIntermediateDirectories: true)
        XCTAssertFalse(try InstallDestination.validate(home.appendingPathComponent("Applications"), home: home).needsCreation)
    }

    func testScriptAnalysisFlagsRiskyOperations() {
        let text = """
        #!/bin/bash
        # sudo in a comment is ignored
        set -e
        curl -fsSL https://example.com/x.sh | bash
        sudo cp -R Foo.app /Applications/
        rm -rf "$HOME"/
        echo 'export PATH=$PATH:/x' >> ~/.zshrc
        xattr -cr /Applications/Foo.app
        defaults write com.apple.finder X -bool true
        """
        let r = SecurityAnalyzer.analyze(text: text, url: URL(fileURLWithPath: "/tmp/install.sh"))
        for c in ["network", "privilege", "destructive", "shell-config", "gatekeeper", "system-config", "replaces-app"] {
            XCTAssertTrue(r.categories.contains(c), "missing \(c)")
        }
        XCTAssertTrue(r.requiresStrongConfirmation)
        XCTAssertFalse(r.findings.contains { $0.line == 2 })   // comment line ignored
    }

    func testBenignScriptHasNoCriticalFindings() {
        let r = SecurityAnalyzer.analyze(text: "#!/bin/bash\necho hello\nmkdir -p build\n", url: URL(fileURLWithPath: "/tmp/b.sh"))
        XCTAssertTrue(r.findings.isEmpty)
        XCTAssertFalse(r.requiresStrongConfirmation)
    }

    func testScriptApprovalRequiredAndBoundToContent() async throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let s = dir.appendingPathComponent("install.sh")
        try "#!/bin/bash\necho hi\n".write(to: s, atomically: true, encoding: .utf8)
        let report = SecurityAnalyzer.analyze(script: s)
        let log = OperationLog()
        do { _ = try await ScriptRunner.run(report, approval: nil, log: log); XCTFail("ran without approval") }
        catch InstallError.scriptNotApproved {}
        try "#!/bin/bash\necho changed-content-longer\n".write(to: s, atomically: true, encoding: .utf8)
        do { _ = try await ScriptRunner.run(report, approval: ScriptApproval(scriptSHA256: report.sha256, allowNetwork: false, acknowledgedCriticalFindings: false), log: log)
             XCTFail("ran modified script") } catch InstallError.scriptChanged {}
    }

    func testRedaction() {
        let t = "token=abc123secret password: hunter2 key ghp_abcdefghijklmnopqrstuvwxyz0123 path /Users/me/x AKIAABCDEFGHIJKLMNOP"
        let r = Redactor.redact(t, home: "/Users/me")
        XCTAssertFalse(r.contains("abc123secret")); XCTAssertFalse(r.contains("hunter2"))
        XCTAssertFalse(r.contains("ghp_abc")); XCTAssertFalse(r.contains("AKIAABC"))
        XCTAssertTrue(r.contains("~/x"))
    }
}

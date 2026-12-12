import XCTest
@testable import DropInstallCore

final class DetectionTests: XCTestCase {
    func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testXcodeAndSwiftPackageDetection() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        try write("// pbx", root.appendingPathComponent("My.xcodeproj/project.pbxproj"))
        try write("// swift-tools-version:5.9\nlet package = Package(targets: [.executableTarget(name: \"x\")])", root.appendingPathComponent("Package.swift"))
        try write("#!/bin/bash\n", root.appendingPathComponent("build.sh"))
        try write("# Hi", root.appendingPathComponent("README.md"))
        let scan = ProjectDetector.scan(root: root)
        XCTAssertTrue(scan.projects.contains { $0.kind == .xcodeProject })
        XCTAssertTrue(scan.projects.contains { $0.kind == .swiftPackage && $0.indicators.contains("declares an executable product") })
        XCTAssertEqual(scan.scripts.map(\.lastPathComponent), ["build.sh"])
        XCTAssertEqual(scan.readmes.count, 1)
        XCTAssertFalse(scan.projects.contains { $0.kind == .scriptBased })   // a build system exists, so not script-based
    }

    func testXcodeGenNeedsTargetsKey() throws {
        let a = try makeTempDir(), b = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }
        try write("name: X\ntargets:\n  X: {}", a.appendingPathComponent("project.yml"))
        try write("some: other\nyaml: file", b.appendingPathComponent("project.yml"))
        XCTAssertTrue(ProjectDetector.scan(root: a).projects.contains { $0.kind == .xcodeGen })
        XCTAssertTrue(ProjectDetector.scan(root: b).projects.isEmpty)
    }

    func testOtherEcosystemsAndNoInventedBuild() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        try write("[package]", root.appendingPathComponent("Cargo.toml"))
        try write("cmake_minimum_required()", root.appendingPathComponent("CMakeLists.txt"))
        try write("{}", root.appendingPathComponent("package.json"))
        let kinds = Set(ProjectDetector.scan(root: root).projects.map(\.kind))
        XCTAssertTrue(kinds.isSuperset(of: [.rust, .cmake, .node]))
        XCTAssertFalse(ProjectKind.rust.isBuildable)
    }

    func testScriptOnlyProjectAndAppBundlesAreFound() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        try write("#!/bin/bash\n", root.appendingPathComponent("install.sh"))
        try makeFakeApp(in: root.appendingPathComponent("dist"))
        let scan = ProjectDetector.scan(root: root)
        XCTAssertTrue(scan.projects.contains { $0.kind == .scriptBased })
        XCTAssertEqual(scan.appBundles.map(\.lastPathComponent), ["Fake.app"])
    }

    func testSkippedDirectoriesAreNotScanned() throws {
        let root = try makeTempDir(); defer { try? FileManager.default.removeItem(at: root) }
        try write("{}", root.appendingPathComponent("node_modules/dep/package.json"))
        XCTAssertTrue(ProjectDetector.scan(root: root).projects.isEmpty)
    }

    func testFileTypeDetection() throws {
        let dir = try makeTempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let zip = dir.appendingPathComponent("a.zip"); try Data([0x50, 0x4B, 3, 4, 0, 0]).write(to: zip)
        XCTAssertEqual(FileTypeDetector.detect(zip).kind, .zip); XCTAssertNil(FileTypeDetector.detect(zip).warning)
        let fake = dir.appendingPathComponent("b.zip"); try "hello".write(to: fake, atomically: true, encoding: .utf8)
        XCTAssertNotNil(FileTypeDetector.detect(fake).warning)
        let gz = dir.appendingPathComponent("c.tar.gz"); try Data([0x1F, 0x8B, 8]).write(to: gz)
        XCTAssertEqual(FileTypeDetector.detect(gz).kind, .tarGz)
        XCTAssertEqual(FileTypeDetector.detect(try makeFakeApp(in: dir)).kind, .app)
        XCTAssertEqual(FileTypeDetector.detect(dir).kind, .directory)
        let sniff = dir.appendingPathComponent("noext"); try Data([0x50, 0x4B, 3, 4]).write(to: sniff)
        XCTAssertEqual(FileTypeDetector.detect(sniff).kind, .zip)
    }

    func testArchitectureParsing() {
        let arm = 0x0100000C as UInt32, x86 = 0x01000007 as UInt32
        XCTAssertEqual(ArchitectureDetector.architectures(inHeader: fatHeader(cpuTypes: [x86, arm])), [.arm64, .x86_64])
        XCTAssertEqual(ArchitectureDetector.architectures(inHeader: [0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]), [.arm64])
        XCTAssertEqual(ArchitectureDetector.architectures(inHeader: [0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01]), [.x86_64])
        XCTAssertTrue(ArchitectureDetector.architectures(inHeader: Array("#!/bin/sh".utf8)).isEmpty)
        XCTAssertTrue(ArchitectureDetector.isCompatible([.x86_64], host: .arm64))      // Rosetta
        XCTAssertFalse(ArchitectureDetector.isCompatible([.arm64], host: .x86_64))
        XCTAssertTrue(ArchitectureDetector.isCompatible([], host: .x86_64))
    }

    func testBuildCommandConstruction() {
        let root = URL(fileURLWithPath: "/tmp/proj")
        let ws = DetectedProject(kind: .xcodeWorkspace, root: root, mainFile: root.appendingPathComponent("A.xcworkspace"))
        let c = BuildCommandFactory.xcodebuild(project: ws, scheme: "My App", configuration: "Release",
                                               derivedData: URL(fileURLWithPath: "/tmp/dd"), jobs: 4)
        XCTAssertEqual(c.executable, "/usr/bin/xcodebuild")
        XCTAssertEqual(c.arguments, ["-workspace", "/tmp/proj/A.xcworkspace", "-scheme", "My App", "-configuration", "Release",
                                     "-derivedDataPath", "/tmp/dd", "-destination", "platform=macOS", "-jobs", "4", "build"])
        let pr = DetectedProject(kind: .xcodeProject, root: root, mainFile: root.appendingPathComponent("A.xcodeproj"))
        XCTAssertEqual(BuildCommandFactory.list(project: pr).arguments, ["-project", "/tmp/proj/A.xcodeproj", "-list", "-json"])
        XCTAssertEqual(BuildCommandFactory.swiftBuild(root: root, configuration: "Release").arguments, ["build", "-c", "release"])
        let json = #"{"project":{"schemes":["A","B"],"configurations":["Debug","Release"],"targets":["A"]}}"#
        let l = BuildCommandFactory.parseListing(Data(json.utf8))
        XCTAssertEqual(l?.schemes, ["A", "B"]); XCTAssertEqual(l?.configurations, ["Debug", "Release"])
        XCTAssertNil(BuildCommandFactory.parseListing(Data("nope".utf8)))
    }

    func testSignatureAndDmgParsing() {
        let details = "Executable=/x\nAuthority=Developer ID Application: Acme (ABCDE12345)\nTeamIdentifier=ABCDE12345\n"
        let r = SignatureVerifier.parse(codesignDetails: details, verifyExit: 0, spctlOutput: "/x: accepted\nsource=Notarized Developer ID", spctlExit: 0)
        XCTAssertTrue(r.isSigned && r.structureValid && r.notarized == true)
        XCTAssertEqual(r.teamID, "ABCDE12345")
        let u = SignatureVerifier.parse(codesignDetails: "/x: code object is not signed at all", verifyExit: 1, spctlOutput: "", spctlExit: 3)
        XCTAssertFalse(u.isSigned)
        let pk = SignatureVerifier.parse(pkgutilOutput: "Package \"x.pkg\":\n   Status: signed by a developer certificate issued by Apple\n   Certificate Chain:\n    1. Developer ID Installer: Acme\n")
        XCTAssertTrue(pk.isSigned)
        let plist = """
        <?xml version="1.0"?><plist version="1.0"><dict><key>system-entities</key><array>
        <dict><key>dev-entry</key><string>/dev/disk4s1</string><key>mount-point</key><string>/Volumes/App</string></dict>
        <dict><key>dev-entry</key><string>/dev/disk4</string></dict></array></dict></plist>
        """
        let m = DiskImageService.parseAttach(plist: Data(plist.utf8))
        XCTAssertEqual(m.count, 1); XCTAssertEqual(m[0].mountPoint.path, "/Volumes/App")
    }
}

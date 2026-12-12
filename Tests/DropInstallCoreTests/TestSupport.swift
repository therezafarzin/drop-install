import Foundation
import XCTest
@testable import DropInstallCore

func makeTempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("DITests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

@discardableResult
func makeFakeApp(in dir: URL, name: String = "Fake", bundleID: String = "com.example.fake", version: String = "1.0", marker: String = "v1") throws -> URL {
    let app = dir.appendingPathComponent("\(name).app")
    let macos = app.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
    let plist: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundleName": name, "CFBundleExecutable": name, "CFBundleShortVersionString": version]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
    let exe = macos.appendingPathComponent(name)
    try "#!/bin/sh\necho \(marker)\n".write(to: exe, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
    try marker.write(to: app.appendingPathComponent("Contents/marker.txt"), atomically: true, encoding: .utf8)
    return app
}

struct StubVerifier: SignatureVerifying {
    var structureValid = true
    var signed = true
    func verifyApp(_ url: URL) async -> SignatureReport {
        SignatureReport(isSigned: signed, structureValid: structureValid, authority: "Stub", details: "stub")
    }
    func verifyPackage(_ url: URL) async -> SignatureReport { await verifyApp(url) }
}

/// Builds a fat Mach-O header containing the given CPU types (big-endian, as on disk).
func fatHeader(cpuTypes: [UInt32]) -> [UInt8] {
    func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    var b = be(0xCAFEBABE) + be(UInt32(cpuTypes.count))
    for t in cpuTypes { b += be(t) + be(0) + be(0) + be(0) + be(0) }
    return b
}

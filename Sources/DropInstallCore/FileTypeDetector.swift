import Foundation

public struct FileTypeResult: Sendable {
    public let kind: FileKind
    public let warning: String?
}

public enum FileTypeDetector {
    public static func detect(_ url: URL, fm: FileManager = .default) -> FileTypeResult {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return .init(kind: .unknown, warning: "File not found.") }
        let name = url.lastPathComponent.lowercased()
        if isDir.boolValue {
            if name.hasSuffix(".app") { return .init(kind: .app, warning: nil) }
            if name.hasSuffix(".mpkg") { return .init(kind: .mpkg, warning: nil) }
            if name.hasSuffix(".pkg") { return .init(kind: .pkg, warning: nil) }
            return .init(kind: .directory, warning: nil)
        }
        let head = readHead(url, count: 600)
        func mismatch(_ expected: String) -> String { "The file extension says \(expected) but its contents don't look like it." }
        if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") {
            return .init(kind: .tarGz, warning: isGzip(head) ? nil : mismatch("gzip"))
        }
        if name.hasSuffix(".gz") { return .init(kind: .gz, warning: isGzip(head) ? nil : mismatch("gzip")) }
        if name.hasSuffix(".zip") { return .init(kind: .zip, warning: head.starts(with: [0x50, 0x4B]) ? nil : mismatch("ZIP")) }
        if name.hasSuffix(".7z") { return .init(kind: .sevenZ, warning: head.starts(with: [0x37, 0x7A, 0xBC, 0xAF]) ? nil : mismatch("7-Zip")) }
        if name.hasSuffix(".tar") { return .init(kind: .tar, warning: nil) }
        if name.hasSuffix(".dmg") { return .init(kind: .dmg, warning: nil) }   // hdiutil verify is authoritative
        if name.hasSuffix(".pkg") || name.hasSuffix(".mpkg") {
            let flat = head.starts(with: [0x78, 0x61, 0x72, 0x21])             // "xar!"
            return .init(kind: name.hasSuffix(".mpkg") ? .mpkg : .pkg, warning: flat ? nil : mismatch("an installer package"))
        }
        if name.hasSuffix(".sh") || name.hasSuffix(".command") { return .init(kind: .script, warning: nil) }
        // Extensionless: sniff.
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .init(kind: .zip, warning: "No file extension; detected a ZIP archive from its contents.") }
        if isGzip(head) { return .init(kind: .gz, warning: "No file extension; detected gzip from its contents.") }
        return .init(kind: .unknown, warning: nil)
    }

    private static func isGzip(_ d: [UInt8]) -> Bool { d.count >= 2 && d[0] == 0x1F && d[1] == 0x8B }

    static func readHead(_ url: URL, count: Int) -> [UInt8] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        return Array((try? h.read(upToCount: count)) ?? Data())
    }
}

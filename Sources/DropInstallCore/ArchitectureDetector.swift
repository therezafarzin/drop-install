import Foundation

public enum ArchitectureDetector {
    public static func host() -> Architecture {
        #if arch(arm64)
        return .arm64
        #elseif arch(x86_64)
        return .x86_64
        #else
        return .other
        #endif
    }

    private static func u32(_ b: [UInt8], _ o: Int, big: Bool) -> UInt32? {
        guard o >= 0, o + 4 <= b.count else { return nil }
        let s = Array(b[o..<o + 4])
        return big ? (UInt32(s[0]) << 24 | UInt32(s[1]) << 16 | UInt32(s[2]) << 8 | UInt32(s[3]))
                   : (UInt32(s[3]) << 24 | UInt32(s[2]) << 16 | UInt32(s[1]) << 8 | UInt32(s[0]))
    }

    private static func arch(forCPUType t: UInt32) -> Architecture {
        switch t {
        case 0x0100000C: return .arm64
        case 0x01000007: return .x86_64
        case 0x00000007: return .i386
        default: return .other
        }
    }

    /// Parses the start of a Mach-O or universal ("fat") binary.
    public static func architectures(inHeader bytes: [UInt8]) -> [Architecture] {
        guard let magicBE = u32(bytes, 0, big: true) else { return [] }
        switch magicBE {
        case 0xCAFEBABE, 0xCAFEBABF:                       // fat / fat64, big-endian fields
            let is64 = magicBE == 0xCAFEBABF
            guard let n = u32(bytes, 4, big: true), n > 0, n < 16 else { return [] }
            let stride = is64 ? 32 : 20
            var out: [Architecture] = []
            for i in 0..<Int(n) {
                if let cpu = u32(bytes, 8 + i * stride, big: true) { out.append(arch(forCPUType: cpu)) }
            }
            return Array(Set(out)).sorted { $0.rawValue < $1.rawValue }
        case 0xCFFAEDFE, 0xCEFAEDFE:                       // thin Mach-O, little-endian
            if let cpu = u32(bytes, 4, big: false) { return [arch(forCPUType: cpu)] }
            return []
        default: return []
        }
    }

    public static func architectures(ofMachO url: URL) -> [Architecture] {
        architectures(inHeader: FileTypeDetector.readHead(url, count: 4096))
    }

    public static func architectures(ofApp app: URL) -> [Architecture] {
        guard let meta = try? AppInspector.metadata(of: app), let exe = meta.executableURL else { return [] }
        return architectures(ofMachO: exe)
    }

    /// Apple Silicon runs x86_64 through Rosetta; Intel Macs cannot run arm64-only code.
    public static func isCompatible(_ appArchs: [Architecture], host: Architecture = ArchitectureDetector.host()) -> Bool {
        if appArchs.isEmpty { return true }          // unknown (script-based or non-Mach-O launcher): don't block
        switch host {
        case .arm64: return appArchs.contains(.arm64) || appArchs.contains(.x86_64)
        case .x86_64: return appArchs.contains(.x86_64)
        default: return true
        }
    }
}

public struct AppMetadata: Codable, Hashable, Sendable {
    public var name: String
    public var bundleID: String
    public var version: String
    public var build: String?
    public var executableName: String?
    public var minimumSystemVersion: String?
    public var bundleURL: URL
    public var executableURL: URL? { executableName.map { bundleURL.appendingPathComponent("Contents/MacOS/\($0)") } }
}

public enum AppInspector {
    public static func metadata(of app: URL) throws -> AppMetadata {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let obj = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = obj as? [String: Any] else {
            throw InstallError.invalidBundle("missing or unreadable Contents/Info.plist in \(app.lastPathComponent)")
        }
        guard let bundleID = dict["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw InstallError.invalidBundle("Info.plist has no CFBundleIdentifier")
        }
        let fallbackName = app.deletingPathExtension().lastPathComponent
        let name = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String) ?? fallbackName
        return AppMetadata(
            name: name, bundleID: bundleID,
            version: (dict["CFBundleShortVersionString"] as? String) ?? "—",
            build: dict["CFBundleVersion"] as? String,
            executableName: dict["CFBundleExecutable"] as? String,
            minimumSystemVersion: dict["LSMinimumSystemVersion"] as? String,
            bundleURL: app)
    }

    /// Finds apps with the same bundle identifier in the given folders (top level only).
    public static func findExisting(bundleID: String, in folders: [URL], fm: FileManager = .default) -> [URL] {
        var out: [URL] = []
        for dir in folders {
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension == "app" {
                if (try? metadata(of: item))?.bundleID == bundleID { out.append(item) }
            }
        }
        return out
    }
}

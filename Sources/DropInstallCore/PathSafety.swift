import Foundation

public enum PathSafety {
    /// An archive entry is safe if it is relative, NUL-free and never climbs out with "..".
    public static func isSafeRelativePath(_ entry: String) -> Bool {
        if entry.isEmpty || entry.contains("\0") { return false }
        if entry.hasPrefix("/") || entry.hasPrefix("~") || entry.hasPrefix("\\") { return false }
        if entry.count >= 2, entry.dropFirst().first == ":" { return false }        // C:\ style
        let parts = entry.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true)
        var depth = 0
        for p in parts {
            if p == ".." { depth -= 1; if depth < 0 { return false } }
            else if p != "." { depth += 1 }
        }
        return !parts.contains("..")   // stricter: any ".." component is rejected
    }

    /// True when `url` resolves (following symlinks) to `root` or something inside it.
    public static func isContained(_ url: URL, in root: URL) -> Bool {
        let r = root.resolvingSymlinksInPath().standardizedFileURL.path
        let p = url.resolvingSymlinksInPath().standardizedFileURL.path
        return p == r || p.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// Walks an extracted tree and reports symlinks that point outside it.
    public static func validateSymlinks(in root: URL, fm: FileManager = .default) -> [SecurityFinding] {
        var findings: [SecurityFinding] = []
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else { return findings }
        let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
        for case let url as URL in en {
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true,
                  let target = try? fm.destinationOfSymbolicLink(atPath: url.path) else { continue }
            let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
            if target.hasPrefix("/") {
                findings.append(SecurityFinding(.warning, "symlink", "Absolute symbolic link to \(target)", source: rel))
            } else {
                let resolved = url.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL
                let p = resolved.path
                if !(p == rootResolved.path || p.hasPrefix(rootResolved.path + "/")) &&
                    !(p == root.standardizedFileURL.path || p.hasPrefix(root.standardizedFileURL.path + "/")) {
                    findings.append(SecurityFinding(.critical, "symlink", "Symbolic link escapes the archive: \(target)", source: rel))
                }
            }
        }
        return findings
    }

    public static func directorySize(_ url: URL, fm: FileManager = .default) -> Int64 {
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in en {
            let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    public static func availableCapacity(at url: URL) -> Int64 {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" { probe.deleteLastPathComponent() }
        if let v = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let c = v.volumeAvailableCapacityForImportantUsage { return c }
        if let a = try? FileManager.default.attributesOfFileSystem(forPath: probe.path),
           let n = a[.systemFreeSize] as? NSNumber { return n.int64Value }
        return Int64.max
    }
}

public struct DestinationInfo: Sendable { public let url: URL; public let needsCreation: Bool }

public enum InstallDestination {
    static let forbiddenPrefixes = ["/System", "/usr", "/bin", "/sbin", "/etc", "/var", "/private", "/Library", "/dev", "/cores", "/opt", "/Volumes"]

    /// Allowed: /Applications (and subfolders) or anything inside the user's home folder.
    public static func validate(_ dir: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                fm: FileManager = .default) throws -> DestinationInfo {
        let std = dir.standardizedFileURL
        let path = std.path
        guard path.hasPrefix("/") else { throw InstallError.destinationRejected("path must be absolute") }
        let homePath = home.standardizedFileURL.path
        let inHome = path == homePath || path.hasPrefix(homePath + "/")
        let inApplications = path == "/Applications" || path.hasPrefix("/Applications/")
        if !inHome && forbiddenPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            throw InstallError.destinationRejected("\(path) is a protected system location")
        }
        guard inHome || inApplications else {
            throw InstallError.destinationRejected("install into ~/Applications, /Applications or a folder in your home directory")
        }
        if path == homePath { throw InstallError.destinationRejected("choose a folder inside your home directory, not the home directory itself") }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw InstallError.destinationRejected("\(path) is a file, not a folder") }
            guard fm.isWritableFile(atPath: path) else { throw InstallError.destinationNotWritable(path) }
            return DestinationInfo(url: std, needsCreation: false)
        }
        // Not present: the nearest existing ancestor must be writable so we can create it.
        var parent = std.deletingLastPathComponent()
        while !fm.fileExists(atPath: parent.path), parent.path != "/" { parent.deleteLastPathComponent() }
        guard fm.isWritableFile(atPath: parent.path) else { throw InstallError.destinationNotWritable(path) }
        return DestinationInfo(url: std, needsCreation: true)
    }
}

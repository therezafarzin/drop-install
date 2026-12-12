import Foundation

public enum ArchiveInspector {
    static let nestedExtensions: Set<String> = ["zip", "dmg", "pkg", "mpkg", "tar", "tgz", "gz", "7z", "xz", "bz2"]

    /// Pure validation of an entry list (testable without any archive on disk).
    public static func validate(entries: [String]) -> [SecurityFinding] {
        var findings: [SecurityFinding] = []
        for e in entries where !PathSafety.isSafeRelativePath(e) {
            findings.append(SecurityFinding(.critical, "path-traversal", "Unsafe path in archive: \(e)", source: e))
        }
        if entries.count > 250_000 {
            findings.append(SecurityFinding(.warning, "size", "Archive contains an unusually large number of entries (\(entries.count))."))
        }
        return findings
    }

    public static func nestedArchives(in entries: [String]) -> [String] {
        entries.filter { e in
            let ext = (e as NSString).pathExtension.lowercased()
            return nestedExtensions.contains(ext) && !e.contains(".app/")
        }
    }

    public static func listEntries(archive: URL, kind: FileKind, log: OperationLog? = nil) async throws -> [String] {
        let result: ProcessResult
        switch kind {
        case .zip: result = try await ProcessRunner.run("/usr/bin/unzip", ["-Z1", archive.path], timeout: 120)
        case .tar, .tarGz: result = try await ProcessRunner.run("/usr/bin/tar", ["-tf", archive.path], timeout: 120)
        case .gz: return [archive.deletingPathExtension().lastPathComponent]
        default: throw InstallError.unsupportedFormat(kind.displayName)
        }
        guard result.succeeded else { throw InstallError.invalidArchive(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return result.stdout.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Lists, validates, checks disk space, extracts into `destination`, then re-validates the extracted tree.
    /// On any critical finding the extracted files are removed and an error is thrown.
    @discardableResult
    public static func extract(archive: URL, kind: FileKind, to destination: URL, log: OperationLog,
                               fm: FileManager = .default) async throws -> [SecurityFinding] {
        if kind == .sevenZ {
            throw InstallError.unsupportedFormat("7-Zip archives can't be extracted safely without a bundled extractor. Extract it with a trusted tool and drop the resulting folder.")
        }
        let entries = try await listEntries(archive: archive, kind: kind)
        var findings = validate(entries: entries)
        let bad = findings.filter { $0.severity == .critical }
        if !bad.isEmpty { throw InstallError.maliciousArchive(bad.compactMap(\.source)) }

        let size = (try? fm.attributesOfItem(atPath: archive.path)[.size] as? Int64) ?? 0
        let needed = size * 6 + 50_000_000
        let available = PathSafety.availableCapacity(at: destination)
        if available < needed { throw InstallError.insufficientDiskSpace(needed: needed, available: available) }

        try fm.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let result: ProcessResult
        switch kind {
        case .zip: result = try await ProcessRunner.runLogged("/usr/bin/ditto", ["-x", "-k", archive.path, destination.path], timeout: 1800, log: log)
        case .tar, .tarGz: result = try await ProcessRunner.runLogged("/usr/bin/tar", ["-xf", archive.path, "-C", destination.path], timeout: 1800, log: log)
        case .gz:
            let out = destination.appendingPathComponent(archive.deletingPathExtension().lastPathComponent)
            result = try await ProcessRunner.runLogged("/bin/sh", ["-c", "/usr/bin/gzip -dc \"$1\" > \"$2\"", "sh", archive.path, out.path], timeout: 600, log: log)
        default: throw InstallError.unsupportedFormat(kind.displayName)
        }
        guard result.succeeded else {
            try? fm.removeItem(at: destination)
            throw InstallError.invalidArchive(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        findings += PathSafety.validateSymlinks(in: destination)
        if findings.contains(where: { $0.severity == .critical }) {
            try? fm.removeItem(at: destination)
            throw InstallError.maliciousArchive(findings.filter { $0.severity == .critical }.compactMap(\.source))
        }
        let nested = nestedArchives(in: entries)
        if !nested.isEmpty {
            findings.append(SecurityFinding(.info, "nested", "Contains \(nested.count) nested archive(s), e.g. \(nested[0])."))
        }
        return findings
    }
}

public enum Workspace {
    /// Creates a private (0700) unique directory under `base`.
    public static func make(base: URL? = nil, fm: FileManager = .default) throws -> URL {
        let root = base ?? fm.temporaryDirectory.appendingPathComponent("DropInstall", isDirectory: true)
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }
}

import Foundation

/// Moves an existing item aside (same volume, so atomic) and can put it back if a replacement fails.
public struct RollbackManager: Sendable {
    public struct Backup: Sendable { public let original: URL; public let backup: URL }
    public init() {}

    public func backup(_ item: URL, fm: FileManager = .default) throws -> Backup {
        let dir = item.deletingLastPathComponent().appendingPathComponent(".DropInstall-backup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(item.lastPathComponent)
        try fm.moveItem(at: item, to: dest)
        return Backup(original: item, backup: dest)
    }

    /// Removes whatever now occupies the original path and restores the backup.
    public func restore(_ b: Backup, fm: FileManager = .default) throws {
        if fm.fileExists(atPath: b.original.path) { try fm.removeItem(at: b.original) }
        try fm.moveItem(at: b.backup, to: b.original)
        try? fm.removeItem(at: b.backup.deletingLastPathComponent())
    }

    public func discard(_ b: Backup, fm: FileManager = .default) {
        try? fm.removeItem(at: b.backup.deletingLastPathComponent())
    }
}

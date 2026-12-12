import Foundation

private func supportDir() -> URL {
    let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DropInstall", isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private func makeEncoder() -> JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601; return e }
private func makeDecoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

public struct HistoryEntry: Codable, Identifiable, Hashable, Sendable {
    public enum StepResult: String, Codable, Sendable { case notRun, success, failed }
    public var id: UUID
    public var timestamp: Date
    public var sourceName: String
    public var projectKind: ProjectKind?
    public var fileKind: FileKind
    public var operationType: String
    public var buildResult: StepResult
    public var installResult: StepResult
    public var outcome: OperationOutcome
    public var duration: TimeInterval
    public var errors: [String]
    public var warnings: [String]
    public var reportPath: String?
    public var sourcePath: String?
    public init(id: UUID = UUID(), timestamp: Date = Date(), sourceName: String, projectKind: ProjectKind? = nil, fileKind: FileKind,
                operationType: String, buildResult: StepResult, installResult: StepResult, outcome: OperationOutcome,
                duration: TimeInterval, errors: [String] = [], warnings: [String] = [], reportPath: String? = nil, sourcePath: String? = nil) {
        self.id = id; self.timestamp = timestamp; self.sourceName = sourceName; self.projectKind = projectKind; self.fileKind = fileKind
        self.operationType = operationType; self.buildResult = buildResult; self.installResult = installResult; self.outcome = outcome
        self.duration = duration; self.errors = errors; self.warnings = warnings; self.reportPath = reportPath; self.sourcePath = sourcePath
    }
}

public actor InstallationHistoryStore {
    private let file: URL
    private var entries: [HistoryEntry]

    public init(directory: URL? = nil) {
        file = (directory ?? supportDir()).appendingPathComponent("history.json")
        if let d = try? Data(contentsOf: file), let e = try? makeDecoder().decode([HistoryEntry].self, from: d) { entries = e } else { entries = [] }
    }
    public func all() -> [HistoryEntry] { entries.sorted { $0.timestamp > $1.timestamp } }
    public func add(_ e: HistoryEntry) throws { entries.append(e); try save() }
    public func remove(id: UUID) throws { entries.removeAll { $0.id == id }; try save() }
    public func clear() throws { entries = []; try save() }
    public func search(_ text: String = "", outcome: OperationOutcome? = nil) -> [HistoryEntry] {
        all().filter { e in
            (outcome == nil || e.outcome == outcome) &&
            (text.isEmpty || e.sourceName.localizedCaseInsensitiveContains(text) || e.operationType.localizedCaseInsensitiveContains(text)
             || (e.projectKind?.displayName.localizedCaseInsensitiveContains(text) ?? false))
        }
    }
    private func save() throws { try makeEncoder().encode(entries).write(to: file, options: .atomic) }
}

public actor ApplicationLibraryManager {
    private let file: URL
    private var apps: [InstalledApp]

    public init(directory: URL? = nil) {
        file = (directory ?? supportDir()).appendingPathComponent("library.json")
        if let d = try? Data(contentsOf: file), let a = try? makeDecoder().decode([InstalledApp].self, from: d) { apps = a } else { apps = [] }
    }
    public func all() -> [InstalledApp] { apps.sorted { $0.installedAt > $1.installedAt } }
    public func add(_ app: InstalledApp) throws {
        apps.removeAll { $0.path == app.path }      // reinstall replaces the record
        apps.append(app); try save()
    }
    public func forget(id: UUID) throws { apps.removeAll { $0.id == id }; try save() }

    /// Moves a DropInstall-managed app to the Trash. Refuses anything not in the library, and requires `confirmed`.
    public func removeFromDisk(id: UUID, confirmed: Bool) throws {
        guard confirmed else { throw InstallError.installFailed("Removal needs explicit confirmation.") }
        guard let app = apps.first(where: { $0.id == id }) else { throw InstallError.installFailed("That application isn't managed by DropInstall.") }
        if let meta = try? AppInspector.metadata(of: app.path), meta.bundleID != app.bundleID {
            throw InstallError.installFailed("The app at that path is no longer the one DropInstall installed, so it was left alone.")
        }
        #if os(macOS)
        if FileManager.default.fileExists(atPath: app.path.path) { try FileManager.default.trashItem(at: app.path, resultingItemURL: nil) }
        #else
        if FileManager.default.fileExists(atPath: app.path.path) { try FileManager.default.removeItem(at: app.path) }
        #endif
        apps.removeAll { $0.id == id }; try save()
    }
    public func isPresent(_ app: InstalledApp) -> Bool { FileManager.default.fileExists(atPath: app.path.path) }
    private func save() throws { try makeEncoder().encode(apps).write(to: file, options: .atomic) }
}

public struct InstallSettings: Codable, Equatable, Sendable {
    public enum Destination: String, Codable, CaseIterable, Sendable { case userApplications, applications }
    public enum Appearance: String, Codable, CaseIterable, Sendable { case system, light, dark }
    public enum LogLevel: String, Codable, CaseIterable, Sendable { case normal, verbose }
    public var destination: Destination = .userApplications
    public var customWorkspace: String? = nil
    public var autoCleanup = true
    public var buildConfiguration = "Release"
    public var runTests = false
    public var notifications = true
    public var appearance: Appearance = .system
    public var logLevel: LogLevel = .normal
    public var maxJobs = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    public var requireValidSignature = false
    public var keepHistoryDays = 365
    public init() {}

    public var destinationURL: URL {
        switch destination {
        case .userApplications: return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        case .applications: return URL(fileURLWithPath: "/Applications", isDirectory: true)
        }
    }
    public var workspaceBase: URL? { customWorkspace.map { URL(fileURLWithPath: $0, isDirectory: true) } }

    public static func load() -> InstallSettings {
        let f = supportDir().appendingPathComponent("settings.json")
        return (try? makeDecoder().decode(InstallSettings.self, from: Data(contentsOf: f))) ?? InstallSettings()
    }
    public func save() { try? makeEncoder().encode(self).write(to: supportDir().appendingPathComponent("settings.json"), options: .atomic) }
}

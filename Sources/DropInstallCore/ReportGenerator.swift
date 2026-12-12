import Foundation

public struct OperationReport: Codable, Identifiable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var sourceName: String
    public var fileKind: FileKind
    public var projectKind: ProjectKind?
    public var operationType: String
    public var outcome: OperationOutcome
    public var duration: TimeInterval
    public var macOSVersion: String
    public var hostArchitecture: Architecture
    public var xcodeVersion: String?
    public var swiftVersion: String?
    public var dependencies: [DependencyStatus]
    public var projectInfo: [String]
    public var commands: [CommandRecord]
    public var log: String
    public var signature: SignatureReport?
    public var verification: VerificationResult?
    public var findings: [SecurityFinding]
    public var warnings: [String]
    public var errors: [String]
    public var installedAppPath: String?

    public init(
        id: UUID,
        createdAt: Date,
        sourceName: String,
        fileKind: FileKind,
        projectKind: ProjectKind?,
        operationType: String,
        outcome: OperationOutcome,
        duration: TimeInterval,
        macOSVersion: String,
        hostArchitecture: Architecture,
        xcodeVersion: String?,
        swiftVersion: String?,
        dependencies: [DependencyStatus],
        projectInfo: [String],
        commands: [CommandRecord],
        log: String,
        signature: SignatureReport?,
        verification: VerificationResult?,
        findings: [SecurityFinding],
        warnings: [String],
        errors: [String],
        installedAppPath: String?
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sourceName = sourceName
        self.fileKind = fileKind
        self.projectKind = projectKind
        self.operationType = operationType
        self.outcome = outcome
        self.duration = duration
        self.macOSVersion = macOSVersion
        self.hostArchitecture = hostArchitecture
        self.xcodeVersion = xcodeVersion
        self.swiftVersion = swiftVersion
        self.dependencies = dependencies
        self.projectInfo = projectInfo
        self.commands = commands
        self.log = log
        self.signature = signature
        self.verification = verification
        self.findings = findings
        self.warnings = warnings
        self.errors = errors
        self.installedAppPath = installedAppPath
    }

}

public enum Redactor {
    static let patterns: [(String, String)] = [
        (#"(?i)((?:api[_-]?key|token|secret|passwd|password|authorization|bearer|credential)[A-Za-z_]*\s*[=:]\s*)[^\s"']+"#, "$1<redacted>"),
        (#"\b(ghp|gho|ghs|github_pat|xox[abp]|sk)[-_][A-Za-z0-9_\-]{16,}"#, "<redacted-token>"),
        (#"\bAKIA[0-9A-Z]{16}\b"#, "<redacted-aws-key>"),
        (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#, "<redacted-private-key>"),
    ]
    public static func redact(_ text: String, home: String = NSHomeDirectory()) -> String {
        var out = text
        for (p, t) in patterns {
            if let re = try? NSRegularExpression(pattern: p) {
                out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: t)
            }
        }
        if home.count > 1 { out = out.replacingOccurrences(of: home, with: "~") }
        return out
    }
}

public struct ReportGenerator: Sendable {
    public let directory: URL
    public init(directory: URL = ReportGenerator.defaultDirectory) { self.directory = directory }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DropInstall/Reports", isDirectory: true)
    }

    /// Everything user-visible is redacted before it is stored.
    public func sanitized(_ r: OperationReport) -> OperationReport {
        var c = r
        c.log = Redactor.redact(r.log)
        c.errors = r.errors.map { Redactor.redact($0) }
        c.warnings = r.warnings.map { Redactor.redact($0) }
        c.commands = r.commands.map { var x = $0; x.arguments = x.arguments.map { Redactor.redact($0) }; return x }
        c.installedAppPath = r.installedAppPath.map { Redactor.redact($0) }
        return c
    }

    @discardableResult
    public func write(_ report: OperationReport) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let name = "\(Int(report.createdAt.timeIntervalSince1970))-\(report.id.uuidString.prefix(8)).json"
        let url = directory.appendingPathComponent(name)
        try enc.encode(sanitized(report)).write(to: url, options: .atomic)
        return url
    }

    public static func load(_ url: URL) throws -> OperationReport {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(OperationReport.self, from: Data(contentsOf: url))
    }

    public func text(_ r: OperationReport) -> String {
        let s = sanitized(r)
        var l: [String] = []
        l.append("DropInstall Report — \(s.sourceName)")
        l.append("Outcome: \(s.outcome.rawValue)   Duration: \(String(format: "%.1fs", s.duration))")
        l.append("macOS \(s.macOSVersion) · \(s.hostArchitecture.rawValue)" + (s.xcodeVersion.map { " · \($0)" } ?? "") + (s.swiftVersion.map { " · \($0)" } ?? ""))
        l.append("Source type: \(s.fileKind.displayName)" + (s.projectKind.map { " · project: \($0.displayName)" } ?? ""))
        l.append("Operation: \(s.operationType)")
        if let p = s.installedAppPath { l.append("Installed at: \(p)") }
        if let sig = s.signature { l.append("Signature: \(sig.summary)") }
        if let v = s.verification {
            l.append("Verification: " + (v.passed ? "PASSED" : "NOT PASSED"))
            for c in v.checks { l.append("  [\(c.passed ? "✓" : "✗")] \(c.name) — \(c.detail)") }
        }
        if !s.findings.isEmpty { l.append("Security findings:"); for f in s.findings { l.append("  [\(f.severity)] \(f.message)" + (f.line.map { " (line \($0))" } ?? "")) } }
        if !s.warnings.isEmpty { l.append("Warnings:"); s.warnings.forEach { l.append("  - \($0)") } }
        if !s.errors.isEmpty { l.append("Errors:"); s.errors.forEach { l.append("  - \($0)") } }
        if !s.commands.isEmpty { l.append("Commands:"); s.commands.forEach { l.append("  \($0.display)  → exit \($0.exitCode)") } }
        l.append("Dependencies:")
        s.dependencies.forEach { l.append("  \($0.tool): " + ($0.found ? ($0.version ?? "found") : "missing")) }
        l.append("\n--- Log ---\n" + s.log)
        return l.joined(separator: "\n")
    }

    public static func systemInfo() -> (macOS: String, arch: Architecture) {
        (ProcessInfo.processInfo.operatingSystemVersionString, ArchitectureDetector.host())
    }
}

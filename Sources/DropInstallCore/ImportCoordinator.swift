import Foundation

public struct AppCandidate: Sendable, Hashable, Identifiable {
    public var id: String { url.path }
    public var url: URL
    public var metadata: AppMetadata?
    public var architectures: [Architecture]
    public var signature: SignatureReport?
    public var existingCopies: [URL]       // same bundle ID already installed elsewhere
    public var problem: String?
}

public enum InstallCandidate: Hashable, Identifiable, Sendable {
    case app(URL), package(URL), project(DetectedProject), script(URL)
    public var id: String {
        switch self {
        case .app(let u): return "app:" + u.path
        case .package(let u): return "pkg:" + u.path
        case .project(let p): return "proj:" + p.id
        case .script(let u): return "script:" + u.path
        }
    }
}

public struct Analysis: Identifiable, Sendable {
    public let id = UUID()
    public var source: URL
    public var fileKind: FileKind
    public var fileSize: Int64
    public var typeWarning: String?
    public var workspace: URL?              // private temp dir created for this import
    public var extractedRoot: URL?
    public var mounted: MountedImage?
    public var scan = ProjectScan()
    public var apps: [AppCandidate] = []
    public var packages: [PackageInfo] = []
    public var scripts: [ScriptReport] = []
    public var findings: [SecurityFinding] = []
    public var dependencies: [DependencyStatus] = []
    public var startedAt = Date()

    public var candidates: [InstallCandidate] {
        var c: [InstallCandidate] = apps.map { .app($0.url) }
        c += packages.map { .package($0.url) }
        c += scan.projects.filter { $0.kind != .scriptBased }.map { .project($0) }
        c += scripts.map { .script($0.url) }
        return c
    }
    public var topSeverity: Severity? { findings.map(\.severity).max() }
}

public final class ImportCoordinator: Sendable {
    private let verifier: SignatureVerifying
    public init(verifier: SignatureVerifying = SignatureVerifier()) { self.verifier = verifier }

    public func analyze(_ url: URL, settings: InstallSettings, log: OperationLog,
                        progress: @escaping @Sendable (OperationStage, String) -> Void) async throws -> Analysis {
        let fm = FileManager.default
        progress(.importing, "Reading \(url.lastPathComponent)")
        guard fm.isReadableFile(atPath: url.path) else { throw InstallError.unreadableSource(url.path) }
        let type = FileTypeDetector.detect(url)
        let size: Int64 = type.kind == .directory || type.kind == .app || type.kind == .mpkg || type.kind == .pkg
            ? PathSafety.directorySize(url) : ((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0)
        var a = Analysis(source: url, fileKind: type.kind, fileSize: size, typeWarning: type.warning)
        if let w = type.warning { a.findings.append(SecurityFinding(.warning, "file-type", w, source: url.lastPathComponent)) }
        log.append("Detected \(type.kind.displayName)")
        try Task.checkCancellation()

        var scanRoot: URL?
        progress(.inspecting, "Looking inside without running anything")
        switch type.kind {
        case .unknown: throw InstallError.unsupportedFormat("DropInstall doesn't recognise “\(url.lastPathComponent)”.")
        case .sevenZ: throw InstallError.unsupportedFormat("7-Zip archives can't be extracted safely without a bundled extractor. Extract with a trusted tool and drop the result.")
        case .dmg:
            try await DiskImageService.verify(url, log: log)
            let m = try await DiskImageService.attach(url, log: log)
            a.mounted = m; scanRoot = m.mountPoint
        case .zip, .tar, .tarGz, .gz:
            let ws = try Workspace.make(base: settings.workspaceBase)
            a.workspace = ws
            let root = ws.appendingPathComponent("extracted", isDirectory: true)
            do { a.findings += try await ArchiveInspector.extract(archive: url, kind: type.kind, to: root, log: log) }
            catch { try? fm.removeItem(at: ws); a.workspace = nil; throw error }
            a.extractedRoot = root; scanRoot = root
        case .pkg, .mpkg:
            a.packages = [await PackageService.inspect(url, verifier: verifier)]
        case .app:
            a.scan.appBundles = [url]
        case .directory:
            scanRoot = url; a.extractedRoot = url
        case .script:
            a.scripts = [SecurityAnalyzer.analyze(script: url)]
        }
        try Task.checkCancellation()

        progress(.identifying, "Working out what this is")
        if let root = scanRoot {
            let s = ProjectDetector.scan(root: root, maxDepth: type.kind == .dmg ? 2 : 3)
            a.scan = s
            a.packages += await withTaskGroup(of: PackageInfo.self) { g in
                for p in s.packages.prefix(6) { g.addTask { await PackageService.inspect(p, verifier: self.verifier) } }
                var out: [PackageInfo] = []; for await r in g { out.append(r) }; return out
            }
        }
        a.scripts += a.scan.scripts.prefix(10).map { SecurityAnalyzer.analyze(script: $0) }

        progress(.checkingRequirements, "Checking tools and compatibility")
        let toolNames = Array(Set(a.scan.projects.flatMap(\.requiredTools)))
        if !toolNames.isEmpty { a.dependencies = await DependencyInspector.inspect(toolNames) }
        let searchDirs = [settings.destinationURL, URL(fileURLWithPath: "/Applications"),
                          fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for app in a.scan.appBundles {
            do {
                let meta = try AppInspector.metadata(of: app)
                let archs = ArchitectureDetector.architectures(ofApp: app)
                var problem: String?
                if !ArchitectureDetector.isCompatible(archs) { problem = "Built for \(archs.map(\.rawValue).joined(separator: ", ")) only; this Mac is \(ArchitectureDetector.host().rawValue)." }
                a.apps.append(AppCandidate(url: app, metadata: meta, architectures: archs, signature: nil,
                                           existingCopies: AppInspector.findExisting(bundleID: meta.bundleID, in: searchDirs), problem: problem))
            } catch {
                a.apps.append(AppCandidate(url: app, metadata: nil, architectures: [], signature: nil, existingCopies: [], problem: error.localizedDescription))
            }
        }
        progress(.securityReview, "Reviewing signatures and scripts")
        for i in a.apps.indices where a.apps[i].metadata != nil { a.apps[i].signature = await verifier.verifyApp(a.apps[i].url) }
        for app in a.apps {
            if let s = app.signature, !s.isSigned { a.findings.append(SecurityFinding(.warning, "signature", "\(app.url.lastPathComponent) is not code-signed.", source: app.url.lastPathComponent)) }
            if let s = app.signature, s.isSigned, !s.structureValid { a.findings.append(SecurityFinding(.critical, "signature", "\(app.url.lastPathComponent) has an invalid signature.", source: app.url.lastPathComponent)) }
            if let s = app.signature, s.isSigned, s.structureValid, s.gatekeeperAccepted == false { a.findings.append(SecurityFinding(.warning, "gatekeeper", "Gatekeeper would not accept \(app.url.lastPathComponent) (not notarized).", source: app.url.lastPathComponent)) }
            if let p = app.problem { a.findings.append(SecurityFinding(.warning, "bundle", p, source: app.url.lastPathComponent)) }
        }
        for p in a.packages where !p.signature.isSigned { a.findings.append(SecurityFinding(.warning, "signature", "\(p.url.lastPathComponent) is not signed.", source: p.url.lastPathComponent)) }
        for s in a.scripts { a.findings += s.findings }
        if !a.scan.nestedArchives.isEmpty { a.findings.append(SecurityFinding(.info, "nested", "Contains nested archives: \(a.scan.nestedArchives.prefix(3).map(\.lastPathComponent).joined(separator: ", "))")) }
        return a
    }

    /// Unmounts images and deletes the private workspace. Only paths DropInstall created are removed.
    public func cleanup(_ a: Analysis, log: OperationLog) async {
        if let m = a.mounted { await DiskImageService.detach(m, log: log) }
        if let ws = a.workspace { try? FileManager.default.removeItem(at: ws) }
    }
}

import Foundation

public struct InstalledApp: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var bundleID: String
    public var version: String
    public var build: String?
    public var path: URL
    public var installedAt: Date
    public var sourceName: String
    public var architectures: [Architecture]
    public var reportID: UUID?
    public var signatureSummary: String?
}

public struct AppInstallOptions: Sendable {
    public var destination: URL
    public var replaceExisting: Bool
    public var requireValidSignature: Bool
    public var sourceName: String
    public init(destination: URL, replaceExisting: Bool = false, requireValidSignature: Bool = false, sourceName: String) {
        self.destination = destination; self.replaceExisting = replaceExisting
        self.requireValidSignature = requireValidSignature; self.sourceName = sourceName
    }
}

public struct AppInstallOutcome: Sendable {
    public var app: InstalledApp
    public var verification: VerificationResult
    public var signature: SignatureReport
}

/// Installs one .app bundle: validate → stage → back up → swap → verify → (rollback on failure).
public final class InstallationCoordinator: Sendable {
    private let verifier: SignatureVerifying
    private let rollback = RollbackManager()
    private let isRunning: @Sendable (String) -> Bool
    private let home: URL

    /// - Parameter isRunning: asks whether an app with the given bundle ID is running (provided by the UI layer).
    public init(verifier: SignatureVerifying = SignatureVerifier(),
                home: URL = FileManager.default.homeDirectoryForCurrentUser,
                isRunning: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.verifier = verifier; self.isRunning = isRunning; self.home = home
    }

    public func install(app source: URL, options: AppInstallOptions, log: OperationLog) async throws -> AppInstallOutcome {
        let fm = FileManager.default
        try Task.checkCancellation()
        let meta = try AppInspector.metadata(of: source)
        let archs = ArchitectureDetector.architectures(ofApp: source)
        guard ArchitectureDetector.isCompatible(archs) else {
            throw InstallError.unsupportedArchitecture(app: archs, host: ArchitectureDetector.host())
        }
        let dest = try InstallDestination.validate(options.destination, home: home, fm: fm)
        let target = dest.url.appendingPathComponent(source.lastPathComponent)
        let exists = fm.fileExists(atPath: target.path)

        if exists {
            guard options.replaceExisting else { throw InstallError.existingApplicationConflict(target) }
            let existingID = (try? AppInspector.metadata(of: target))?.bundleID ?? meta.bundleID
            if isRunning(existingID) || isRunning(meta.bundleID) { throw InstallError.applicationRunning(meta.name) }
        }
        let needed = PathSafety.directorySize(source) * 2
        let free = PathSafety.availableCapacity(at: dest.url)
        if free < needed { throw InstallError.insufficientDiskSpace(needed: needed, available: free) }

        // Signature of the source, before anything is touched.
        let sourceSig = await verifier.verifyApp(source)
        if sourceSig.isSigned && !sourceSig.structureValid { throw InstallError.signatureInvalid("\(source.lastPathComponent) is signed but its signature does not verify.") }
        if options.requireValidSignature && !sourceSig.isSigned { throw InstallError.signatureInvalid("the app is unsigned and your settings require signed apps") }
        if !sourceSig.isSigned { log.warn("\(meta.name) is not code-signed. macOS may block it from opening until you approve it in System Settings.") }

        if dest.needsCreation { try fm.createDirectory(at: dest.url, withIntermediateDirectories: true) }

        // Stage next to the destination so the final swap is an atomic same-volume move.
        let staging = dest.url.appendingPathComponent(".DropInstall-staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(source.lastPathComponent)
        log.append("Copying \(source.lastPathComponent) to \(dest.url.path)")
        let copy = try await ProcessRunner.runLogged("/usr/bin/ditto", [source.path, staged.path], timeout: 1800, log: log)
        guard copy.succeeded else { throw InstallError.installFailed("copy failed: \(copy.stderr.suffix(300))") }
        try Task.checkCancellation()

        var backup: RollbackManager.Backup?
        do {
            if exists {
                backup = try rollback.backup(target)
                log.append("Existing version backed up; it will be restored if anything fails.")
            }
            try fm.moveItem(at: staged, to: target)
        } catch {
            if let b = backup { try? rollback.restore(b) }
            throw error is InstallError ? error : InstallError.installFailed(error.localizedDescription)
        }

        let (verification, sig) = await verify(installed: target, expectedID: meta.bundleID)
        if !verification.passed {
            log.warn("Verification failed; rolling back.")
            if let b = backup {
                do { try rollback.restore(b); log.append("Previous version restored.") }
                catch { log.warn("Could not restore previous version automatically: \(error.localizedDescription). Backup is at \(b.backup.path)") }
            } else { try? fm.removeItem(at: target) }
            let why = verification.checks.filter { !$0.passed }.map { "\($0.name): \($0.detail)" }.joined(separator: "; ")
            throw InstallError.verificationFailed(why)
        }
        if let b = backup { rollback.discard(b) }

        let installed = InstalledApp(id: UUID(), name: meta.name, bundleID: meta.bundleID, version: meta.version, build: meta.build,
                                     path: target, installedAt: Date(), sourceName: options.sourceName,
                                     architectures: archs, reportID: nil, signatureSummary: sig.summary)
        return AppInstallOutcome(app: installed, verification: verification, signature: sig)
    }

    /// Independent post-install checks. Success is never assumed.
    public func verify(installed target: URL, expectedID: String) async -> (VerificationResult, SignatureReport) {
        var checks: [VerificationCheck] = []
        let exists = FileManager.default.fileExists(atPath: target.path)
        checks.append(.init("Bundle exists", exists, target.path))
        guard exists, let meta = try? AppInspector.metadata(of: target) else {
            checks.append(.init("Info.plist readable", false, "Could not read the installed bundle's metadata."))
            return (VerificationResult(checks: checks), .unavailable)
        }
        checks.append(.init("Bundle identifier matches", meta.bundleID == expectedID, meta.bundleID))
        if let exe = meta.executableURL {
            checks.append(.init("Executable present", FileManager.default.isExecutableFile(atPath: exe.path), exe.lastPathComponent))
        }
        let sig = await verifier.verifyApp(target)
        if sig.isSigned { checks.append(.init("Code signature valid", sig.structureValid, sig.summary)) }
        else { checks.append(.init("Code signature", true, "App is unsigned (allowed by your settings)")) }
        return (VerificationResult(checks: checks), sig)
    }
}

import Foundation

public struct WorkflowOptions: Sendable {
    public var settings: InstallSettings
    public var destination: URL
    public var replaceExisting = false
    public var scheme: String?
    public var configuration: String
    public var runTests: Bool
    public var allowNetwork = false
    public var scriptApproval: ScriptApproval?
    public var createReport = true
    public init(settings: InstallSettings) {
        self.settings = settings; destination = settings.destinationURL
        configuration = settings.buildConfiguration; runTests = settings.runTests
    }
}

public struct OperationResult: Sendable {
    public var outcome: OperationOutcome
    public var installed: InstalledApp?
    public var builtProducts: [URL] = []
    public var verification: VerificationResult?
    public var signature: SignatureReport?
    public var report: OperationReport
    public var buildResult: HistoryEntry.StepResult
    public var installResult: HistoryEntry.StepResult
    public var pendingPackage: URL?
    public var receiptsBefore: Set<String> = []
}

/// Orchestrates one operation for a chosen candidate and always returns a report, even on failure.
public final class WorkflowEngine: Sendable {
    private let installer: InstallationCoordinator
    private let builder = BuildCoordinator()
    public init(installer: InstallationCoordinator = InstallationCoordinator()) { self.installer = installer }

    public func execute(_ candidate: InstallCandidate, analysis a: Analysis, options o: WorkflowOptions, log: OperationLog,
                        progress: @escaping @Sendable (OperationStage, String) -> Void) async -> OperationResult {
        let start = Date()
        var errors: [String] = []
        var outcome: OperationOutcome = .failed
        var installed: InstalledApp?, verification: VerificationResult?, sig: SignatureReport?
        var built: [URL] = [], buildRes = HistoryEntry.StepResult.notRun, instRes = HistoryEntry.StepResult.notRun
        var pending: URL?, receipts = Set<String>()
        var projectKind: ProjectKind?, opType = ""
        var info: [String] = ["Source: \(a.source.lastPathComponent) (\(a.fileKind.displayName))"]

        func install(_ app: URL) async throws {
            progress(.installing, "Installing \(app.lastPathComponent)")
            let out = try await installer.install(app: app, options: AppInstallOptions(
                destination: o.destination, replaceExisting: o.replaceExisting,
                requireValidSignature: o.settings.requireValidSignature, sourceName: a.source.lastPathComponent), log: log)
            progress(.verifying, "Verifying the installed app")
            installed = out.app; verification = out.verification; sig = out.signature; instRes = .success
            outcome = verification?.passed == true ? .success : .failed
        }

        do {
            switch candidate {
            case .app(let url):
                opType = "Install application"
                do { try await install(url) } catch { instRes = .failed; throw error }
            case .package(let url):
                opType = "Install package"
                receipts = await PackageService.receipts()
                progress(.installing, "Opening macOS Installer")
                try await PackageService.openInInstaller(url, log: log)
                pending = url; outcome = .awaitingInstaller
                log.append("Handed off to Installer. DropInstall can't confirm the result until Installer finishes.")
            case .project(let p):
                projectKind = p.kind; opType = "Build and install"
                info += ["Project: \(p.kind.displayName)", "Main file: \(p.mainFile?.lastPathComponent ?? "—")"] + p.indicators
                progress(.checkingRequirements, "Checking required tools")
                let deps = a.dependencies.isEmpty ? await DependencyInspector.inspect(p.requiredTools) : a.dependencies
                let missing = DependencyInspector.missing(for: p, in: deps).map(\.tool)
                if !missing.isEmpty { throw InstallError.missingDependencies(missing) }
                let ws = try a.workspace ?? Workspace.make(base: o.settings.workspaceBase)
                progress(.building, "Building \(p.mainFile?.lastPathComponent ?? p.root.lastPathComponent)")
                let res: BuildResult
                do {
                    res = try await builder.build(project: p, options: BuildOptions(scheme: o.scheme, configuration: o.configuration,
                        runTests: o.runTests, allowNetwork: o.allowNetwork, maxJobs: o.settings.maxJobs, workspace: ws), log: log)
                } catch { buildRes = .failed; throw error }
                buildRes = .success; built = res.apps + res.executableProducts
                if let app = res.apps.first {
                    if res.apps.count > 1 { log.warn("The build produced \(res.apps.count) apps; installing \(app.lastPathComponent).") }
                    do { try await install(app) } catch { instRes = .failed; throw error }
                } else {
                    outcome = .builtNotInstalled
                    log.append("Build finished. It produced a command-line binary, not an app bundle, so nothing was installed.")
                }
            case .script(let url):
                opType = "Run install script"
                guard let report = a.scripts.first(where: { $0.url == url }) else { throw InstallError.scriptNotApproved }
                progress(.installing, "Running \(url.lastPathComponent) (approved)")
                let began = Date()
                let r = try await ScriptRunner.run(report, approval: o.scriptApproval, log: log)
                guard r.succeeded else { instRes = .failed; throw InstallError.commandFailed(command: url.lastPathComponent, exitCode: r.exitCode) }
                progress(.verifying, "Looking for applications the script changed")
                let changed = Self.recentlyChangedApps(since: began.addingTimeInterval(-2))
                if changed.isEmpty {
                    outcome = .completedUnverified
                    verification = VerificationResult(checks: [.init("Installed app located", false, "The script finished, but DropInstall found no new or updated app in your Applications folders.")])
                } else {
                    var checks: [VerificationCheck] = []
                    for app in changed.prefix(3) {
                        if let m = try? AppInspector.metadata(of: app) { let (v, s) = await installer.verify(installed: app, expectedID: m.bundleID); checks += v.checks; sig = s
                            installed = InstalledApp(id: UUID(), name: m.name, bundleID: m.bundleID, version: m.version, build: m.build, path: app, installedAt: Date(),
                                                     sourceName: a.source.lastPathComponent, architectures: ArchitectureDetector.architectures(ofApp: app), reportID: nil, signatureSummary: s.summary) }
                    }
                    verification = VerificationResult(checks: checks)
                    outcome = verification!.passed ? .success : .failed; instRes = outcome == .success ? .success : .failed
                }
            }
        } catch is CancellationError {
            outcome = .cancelled; errors.append("Cancelled.")
        } catch let e as InstallError {
            outcome = e.errorDescription == InstallError.cancelled.errorDescription ? .cancelled : .failed
            errors.append((e.errorDescription ?? "Failed") + " " + e.suggestion)
        } catch {
            errors.append(error.localizedDescription)
        }
        if outcome == .failed, errors.isEmpty, let v = verification { errors = v.checks.filter { !$0.passed }.map { "\($0.name): \($0.detail)" } }
        if outcome == .success { progress(.completed, "Done") }

        let sys = ReportGenerator.systemInfo()
        let deps = a.dependencies
        let report = OperationReport(
            id: UUID(), createdAt: start, sourceName: a.source.lastPathComponent, fileKind: a.fileKind, projectKind: projectKind,
            operationType: opType, outcome: outcome, duration: Date().timeIntervalSince(start), macOSVersion: sys.macOS, hostArchitecture: sys.arch,
            xcodeVersion: deps.first { $0.tool == "xcodebuild" }?.version, swiftVersion: deps.first { $0.tool == "swift" }?.version,
            dependencies: deps, projectInfo: info, commands: log.records, log: log.fullText, signature: sig, verification: verification,
            findings: a.findings, warnings: log.warningList, errors: errors, installedAppPath: installed?.path.path)
        var result = OperationResult(outcome: outcome, installed: installed, builtProducts: built, verification: verification, signature: sig,
                                     report: report, buildResult: buildRes, installResult: instRes, pendingPackage: pending)
        result.receiptsBefore = receipts
        if var app = result.installed { app.reportID = report.id; result.installed = app }
        return result
    }

    /// Apps in the standard folders modified at or after `date`.
    static func recentlyChangedApps(since date: Date) -> [URL] {
        let fm = FileManager.default
        let dirs = [fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"), URL(fileURLWithPath: "/Applications")]
        var out: [URL] = []
        for d in dirs {
            for item in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where item.pathExtension == "app" {
                if let m = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m >= date { out.append(item) }
            }
        }
        return out
    }

    /// After the user finishes Installer: compare receipts to decide whether anything was actually installed.
    public func verifyPackageInstall(before: Set<String>) async -> VerificationResult {
        let after = await PackageService.receipts()
        let new = after.subtracting(before)
        return VerificationResult(checks: [.init("New package receipt recorded", !new.isEmpty,
            new.isEmpty ? "No new receipt found. The installation may have been cancelled or failed in Installer." : new.sorted().joined(separator: ", "))])
    }
}

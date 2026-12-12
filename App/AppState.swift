import SwiftUI
import AppKit
import UserNotifications
import DropInstallCore

enum SidebarItem: String, CaseIterable, Identifiable {
    case overview, install, activity, applications, projects, diagnostics, settings
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .install: return "arrow.down.app"
        case .activity: return "clock.arrow.circlepath"
        case .applications: return "app.badge.checkmark"
        case .projects: return "hammer"
        case .diagnostics: return "stethoscope"
        case .settings: return "gearshape"
        }
    }
}

@MainActor @Observable
final class AppState {
    enum Phase { case idle, analyzing, review(Analysis), running, finished(OperationResult), failed(String, String) }

    var selection: SidebarItem? = .overview
    var phase: Phase = .idle
    var stage: OperationStage = .importing
    var stageDetail = ""
    var logText = ""
    var queue: [URL] = []
    var showImporter = false
    var settings = InstallSettings.load() { didSet { settings.save() } }
    var history: [HistoryEntry] = []
    var library: [InstalledApp] = []
    var recentProjects: [URL] = []
    var dependencies: [DependencyStatus] = []
    var xcodeInfo = ""

    // Review-screen state
    var chosen: InstallCandidate?
    var options: WorkflowOptions
    var listing: XcodeListing?
    var listingError: String?
    var scriptApproved = false
    var criticalAcknowledged = false
    var packageVerification: VerificationResult?
    var reportURL: URL?

    private var analysis: Analysis?
    private var task: Task<Void, Never>?
    private var log = OperationLog()
    private let historyStore = InstallationHistoryStore()
    private let libraryStore = ApplicationLibraryManager()
    private let importer = ImportCoordinator()
    private let reports = ReportGenerator()
    private let builder = BuildCoordinator()
    private let engine = WorkflowEngine(installer: InstallationCoordinator(isRunning: { id in
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == id }
    }))

    init() {
        options = WorkflowOptions(settings: InstallSettings.load())
        recentProjects = (UserDefaults.standard.stringArray(forKey: "recentProjects") ?? []).map { URL(fileURLWithPath: $0) }
    }

    // MARK: Lifecycle
    func bootstrap() async {
        await refreshLists()
        dependencies = await DependencyInspector.inspect()
        if let xc = dependencies.first(where: { $0.tool == "xcodebuild" }), xc.found { xcodeInfo = xc.version ?? "" }
    }

    func refreshLists() async {
        history = await historyStore.all()
        library = await libraryStore.all()
    }

    // MARK: Import
    func handleDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        selection = .install
        switch phase {
        case .analyzing, .running: queue.append(contentsOf: urls); return     // never interrupt active work
        default: break
        }
        queue = Array(urls.dropFirst())
        start(urls[0])
    }

    func start(_ url: URL) {
        cleanupCurrent()
        log = makeLog(); logText = ""; chosen = nil; listing = nil; listingError = nil
        scriptApproved = false; criticalAcknowledged = false; packageVerification = nil; reportURL = nil
        phase = .analyzing; stage = .importing; stageDetail = url.lastPathComponent
        let l = log, s = settings
        task = Task {
            do {
                let a = try await importer.analyze(url, settings: s, log: l) { [weak self] st, d in
                    Task { @MainActor in self?.stage = st; self?.stageDetail = d }
                }
                analysis = a
                options = WorkflowOptions(settings: s)
                chosen = a.candidates.first
                noteRecent(url, analysis: a)
                phase = .review(a)
                await loadSchemes()
            } catch {
                fail(error, source: url)
            }
        }
    }

    private func noteRecent(_ url: URL, analysis a: Analysis) {
        guard !a.scan.projects.isEmpty || a.fileKind == .directory else { return }
        recentProjects.removeAll { $0 == url }
        recentProjects.insert(url, at: 0)
        recentProjects = Array(recentProjects.prefix(10))
        UserDefaults.standard.set(recentProjects.map(\.path), forKey: "recentProjects")
    }

    func select(_ c: InstallCandidate) {
        chosen = c; listing = nil; listingError = nil
        options.scheme = nil
        Task { await loadSchemes() }
    }

    func loadSchemes() async {
        guard case .project(let p)? = chosen, p.kind != .swiftPackage, p.kind.isBuildable else { return }
        if p.kind == .xcodeGen { return }        // generating the project modifies the folder; schemes are discovered at build time
        do {
            let l = try await builder.discover(project: p, log: log)
            listing = l
            options.scheme = l.schemes.first
            if l.configurations.contains(options.configuration) == false, let c = l.configurations.first { options.configuration = c }
        } catch { listingError = error.localizedDescription }
    }

    // MARK: Run
    var currentAnalysis: Analysis? { analysis }

    func run() {
        guard case .review(let a) = phase, let c = chosen else { return }
        if case .script(let url) = c, let rep = a.scripts.first(where: { $0.url == url }) {
            options.scriptApproval = scriptApproved
                ? ScriptApproval(scriptSHA256: rep.sha256, allowNetwork: options.allowNetwork, acknowledgedCriticalFindings: criticalAcknowledged) : nil
        }
        log = makeLog(); logText = ""
        phase = .running; stage = .checkingRequirements; stageDetail = ""
        let l = log, o = options
        task = Task {
            let result = await engine.execute(c, analysis: a, options: o, log: l) { [weak self] st, d in
                Task { @MainActor in self?.stage = st; self?.stageDetail = d }
            }
            await finish(result, analysis: a)
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func finish(_ result: OperationResult, analysis a: Analysis) async {
        var res = result
        if let url = try? reports.write(res.report) { reportURL = url }
        try? await historyStore.add(HistoryEntry(
            timestamp: res.report.createdAt, sourceName: res.report.sourceName, projectKind: res.report.projectKind, fileKind: res.report.fileKind,
            operationType: res.report.operationType, buildResult: res.buildResult, installResult: res.installResult, outcome: res.outcome,
            duration: res.report.duration, errors: res.report.errors, warnings: res.report.warnings,
            reportPath: reportURL?.path, sourcePath: a.source.path))
        if res.outcome == .success, let app = res.installed { try? await libraryStore.add(app) }
        await refreshLists()
        if res.outcome != .awaitingInstaller { await importer.cleanup(a, log: log); analysis = nil }
        res.report.log = log.fullText
        phase = .finished(res)
        notify(res)
    }

    private func fail(_ error: Error, source: URL) {
        let hint = (error as? InstallError)?.suggestion ?? ""
        if (error as? InstallError)?.errorDescription == InstallError.cancelled.errorDescription || error is CancellationError { phase = .idle; return }
        let sys = ReportGenerator.systemInfo()
        let report = OperationReport(id: UUID(), createdAt: Date(), sourceName: source.lastPathComponent, fileKind: FileTypeDetector.detect(source).kind,
            projectKind: nil, operationType: "Inspect", outcome: .failed, duration: 0, macOSVersion: sys.macOS, hostArchitecture: sys.arch,
            xcodeVersion: nil, swiftVersion: nil, dependencies: [], projectInfo: [], commands: log.records, log: log.fullText, signature: nil,
            verification: nil, findings: [], warnings: log.warningList, errors: [error.localizedDescription], installedAppPath: nil)
        let url = try? reports.write(report)
        Task {
            try? await historyStore.add(HistoryEntry(sourceName: source.lastPathComponent, fileKind: report.fileKind, operationType: "Inspect",
                buildResult: .notRun, installResult: .notRun, outcome: .failed, duration: 0, errors: [error.localizedDescription], reportPath: url?.path, sourcePath: source.path))
            await refreshLists()
        }
        reportURL = url
        phase = .failed(error.localizedDescription, hint)
    }

    func verifyPackageInstall(before: Set<String>) async {
        packageVerification = await engine.verifyPackageInstall(before: before)
    }

    /// Back to the start (or on to the next queued item).
    func finishAndContinue() {
        cleanupCurrent()
        phase = .idle
        if !queue.isEmpty { start(queue.removeFirst()) }
    }

    private func cleanupCurrent() {
        if let a = analysis { let l = log; Task { await importer.cleanup(a, log: l) } }
        analysis = nil
    }

    private func makeLog() -> OperationLog {
        let l = OperationLog()
        l.onChange = { [weak self] text in Task { @MainActor in self?.logText = String(text.suffix(60_000)) } }
        return l
    }

    // MARK: Library actions
    func open(_ app: InstalledApp) { NSWorkspace.shared.openApplication(at: app.path, configuration: .init()) }
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func remove(_ app: InstalledApp) async {
        do { try await libraryStore.removeFromDisk(id: app.id, confirmed: true) } catch { NSSound.beep() }
        await refreshLists()
    }
    func forget(_ app: InstalledApp) async { try? await libraryStore.forget(id: app.id); await refreshLists() }
    func appExists(_ app: InstalledApp) -> Bool { FileManager.default.fileExists(atPath: app.path.path) }
    func reinstall(sourcePath: String?) {
        guard let p = sourcePath, FileManager.default.fileExists(atPath: p) else { NSSound.beep(); return }
        handleDrop([URL(fileURLWithPath: p)])
    }
    func clearHistory() async { try? await historyStore.clear(); await refreshLists() }

    func report(at path: String?) -> OperationReport? {
        path.flatMap { try? ReportGenerator.load(URL(fileURLWithPath: $0)) }
    }
    var reportsFolder: URL { reports.directory }
    func diagnosticsText() -> String {
        let sys = ReportGenerator.systemInfo()
        var l = ["DropInstall diagnostics", "macOS \(sys.macOS) · \(sys.arch.rawValue)", "Xcode: \(xcodeInfo.isEmpty ? "not found" : xcodeInfo)", "Tools:"]
        l += dependencies.map { "  \($0.tool): " + ($0.found ? ($0.version ?? "found") : "missing") }
        return l.joined(separator: "\n")
    }

    private func notify(_ r: OperationResult) {
        guard settings.notifications, !NSApp.isActive else { return }
        let c = UNMutableNotificationContent()
        c.title = r.outcome.isSuccess ? "Installed" : "DropInstall"
        c.body = r.outcome.isSuccess ? (r.installed?.name ?? r.report.sourceName) + " was installed and verified." : "\(r.report.sourceName): \(r.outcome.rawValue)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
    func requestNotificationPermission() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in } }
}

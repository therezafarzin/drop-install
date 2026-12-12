import SwiftUI
import DropInstallCore

struct InstallFlowView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        Group {
            switch state.phase {
            case .idle:
                VStack(spacing: 20) {
                    DropZone()
                    if !state.queue.isEmpty { Text("\(state.queue.count) more item(s) queued").foregroundStyle(.secondary) }
                }.padding(32).frame(maxWidth: 760)
            case .analyzing, .running: ProgressPanel()
            case .review(let a): ReviewView(analysis: a)
            case .finished(let r): CompletionView(result: r)
            case .failed(let message, let hint): FailureView(message: message, hint: hint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Install")
    }
}

struct FailureView: View {
    @Environment(AppState.self) private var state
    let message: String, hint: String
    @State private var showReport = false
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "xmark.octagon.fill").font(.system(size: 54)).foregroundStyle(.red)
            Text("Couldn't continue").font(.title.weight(.semibold))
            Text(message).multilineTextAlignment(.center).textSelection(.enabled)
            if !hint.isEmpty { Text(hint).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            HStack {
                if let u = state.reportURL, let r = try? ReportGenerator.load(u) {
                    Button("View Report") { showReport = true }.sheet(isPresented: $showReport) { ReportSheet(report: r) }
                }
                Button("Done") { state.finishAndContinue() }.buttonStyle(.borderedProminent)
            }
        }.padding(40).frame(maxWidth: 560)
    }
}

struct ProgressPanel: View {
    @Environment(AppState.self) private var state
    var stages: [OperationStage] { OperationStage.allCases }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(state.stage.title).font(.system(size: 28, weight: .semibold, design: .rounded))
                Text(state.stage.explanation).foregroundStyle(.secondary)
                if !state.stageDetail.isEmpty { Text(state.stageDetail).font(.callout).foregroundStyle(.tertiary).lineLimit(1) }
            }
            ProgressView(value: Double(state.stage.rawValue), total: Double(OperationStage.completed.rawValue)).progressViewStyle(.linear)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(stages.filter { $0 != .completed }, id: \.self) { s in
                    HStack(spacing: 10) {
                        if s.rawValue < state.stage.rawValue { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        else if s == state.stage { ProgressView().controlSize(.small).frame(width: 16, height: 16) }
                        else { Image(systemName: "circle").foregroundStyle(.tertiary) }
                        Text(s.title).foregroundStyle(s.rawValue > state.stage.rawValue ? .tertiary : .primary)
                    }
                }
            }
            DisclosureGroup("Technical Details") {
                ScrollView {
                    Text(state.logText.isEmpty ? "No output yet." : state.logText)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 220).padding(8).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack { Spacer(); Button("Cancel") { state.cancel() } }
        }
        .padding(36).frame(maxWidth: 680)
    }
}

struct CompletionView: View {
    @Environment(AppState.self) private var state
    let result: OperationResult
    @State private var showReport = false

    var style: (String, String, Color) {
        switch result.outcome {
        case .success: return ("Installed", "checkmark.circle.fill", .green)
        case .failed: return ("Installation failed", "xmark.octagon.fill", .red)
        case .cancelled: return ("Cancelled", "minus.circle.fill", .secondary)
        case .builtNotInstalled: return ("Built, but not installed", "hammer.circle.fill", .orange)
        case .awaitingInstaller: return ("Waiting for macOS Installer", "shippingbox.circle.fill", .blue)
        case .completedUnverified: return ("Finished, but not verified", "questionmark.circle.fill", .orange)
        }
    }

    var body: some View {
        let (title, icon, color) = style
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    Image(systemName: icon).font(.system(size: 48)).foregroundStyle(color)
                    VStack(alignment: .leading) {
                        Text(title).font(.system(size: 28, weight: .semibold, design: .rounded))
                        Text(result.installed?.name ?? result.report.sourceName).foregroundStyle(.secondary)
                    }
                }
                if let app = result.installed {
                    Section_(title: "Application") {
                        KeyValueRow("Destination", app.path.path)
                        KeyValueRow("Version", app.version + (app.build.map { " (\($0))" } ?? ""))
                        KeyValueRow("Architecture", app.architectures.isEmpty ? "Not determined" : app.architectures.map(\.displayName).joined(separator: ", "))
                        KeyValueRow("Bundle ID", app.bundleID)
                        if let s = app.signatureSummary { KeyValueRow("Signature", s) }
                    }
                }
                if result.outcome == .awaitingInstaller, let pkg = result.pendingPackage {
                    Section_(title: "Next step") {
                        Text("Finish the installation in the Installer window. macOS will ask for permission if it's needed. Then check the result here.")
                        Button("I've finished — verify") { Task { await state.verifyPackageInstall(before: result.receiptsBefore) } }
                        if let v = state.packageVerification { checks(v) }
                        Text(pkg.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let v = result.verification { Section_(title: "Verification") { checks(v) } }
                if !result.report.errors.isEmpty {
                    Section_(title: "What went wrong") { ForEach(result.report.errors, id: \.self) { Text($0).textSelection(.enabled) } }
                }
                if !result.report.warnings.isEmpty {
                    Section_(title: "Warnings") { ForEach(result.report.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) } }
                }
                HStack {
                    if result.outcome == .success, let app = result.installed {
                        Button("Open Application") { state.open(app) }.buttonStyle(.borderedProminent)
                        Button("Reveal in Finder") { state.reveal(app.path) }
                    }
                    Button("View Report") { showReport = true }
                    Spacer()
                    Button(state.queue.isEmpty ? "Done" : "Next Item") { state.finishAndContinue() }
                }
            }
            .padding(36).frame(maxWidth: 700, alignment: .leading)
        }
        .sheet(isPresented: $showReport) { ReportSheet(report: result.report) }
    }

    private func checks(_ v: VerificationResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(v.checks, id: \.self) { c in
                HStack(alignment: .top) {
                    Image(systemName: c.passed ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(c.passed ? .green : .red)
                    VStack(alignment: .leading) { Text(c.name); Text(c.detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

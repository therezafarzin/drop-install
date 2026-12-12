import SwiftUI
import AppKit
import DropInstallCore

struct ReviewView: View {
    @Environment(AppState.self) private var state
    let analysis: Analysis

    var body: some View {
        @Bindable var state = state
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                if analysis.candidates.isEmpty { nothingFound } else {
                    if analysis.candidates.count > 1 { picker }
                    if let c = state.chosen { detail(for: c) }
                    destination
                    changes
                }
                if !analysis.findings.isEmpty {
                    Section_(title: "Security review") { ForEach(analysis.findings.sorted { $0.severity > $1.severity }.prefix(14)) { FindingRow(f: $0) } }
                }
                if !analysis.dependencies.isEmpty { toolsSection }
                actions
            }
            .padding(32).frame(maxWidth: 780, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    // MARK: Sections
    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(path: analysis.source.path, size: 64)
            VStack(alignment: .leading, spacing: 3) {
                Text(analysis.source.lastPathComponent).font(.system(size: 24, weight: .semibold, design: .rounded)).lineLimit(2)
                Text("\(analysis.fileKind.displayName) · \(byteString(analysis.fileSize))").foregroundStyle(.secondary)
                if let w = analysis.typeWarning { Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            }
        }
    }

    private var nothingFound: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Nothing installable was found", systemImage: "questionmark.folder").font(.headline)
            Text("DropInstall found no app, installer package, supported project or reviewed script, and it won't guess a procedure.")
            if !analysis.scan.nestedArchives.isEmpty {
                Text("It does contain nested archives you can inspect:").foregroundStyle(.secondary)
                ForEach(analysis.scan.nestedArchives.prefix(5), id: \.self) { u in
                    Button("Inspect \(u.lastPathComponent)") { state.start(u) }
                }
            }
            if !analysis.scan.readmes.isEmpty {
                Button("Open \(analysis.scan.readmes[0].lastPathComponent)") { NSWorkspace.shared.open(analysis.scan.readmes[0]) }
            }
        }
    }

    private var picker: some View {
        Section_(title: "What would you like to do?") {
            Text("Several options were found. Choose one:").foregroundStyle(.secondary)
            ForEach(analysis.candidates) { c in
                Button { state.select(c) } label: {
                    HStack { Image(systemName: state.chosen == c ? "largecircle.fill.circle" : "circle"); Text(label(c)); Spacer() }
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func detail(for c: InstallCandidate) -> some View {
        @Bindable var state = state
        switch c {
        case .app(let url):
            if let a = analysis.apps.first(where: { $0.url == url }) {
                Section_(title: "Application") {
                    KeyValueRow("Name", a.metadata?.name ?? url.lastPathComponent)
                    KeyValueRow("Version", a.metadata?.version ?? "—")
                    KeyValueRow("Bundle ID", a.metadata?.bundleID ?? "—")
                    KeyValueRow("Architecture", a.architectures.isEmpty ? "Not determined" : a.architectures.map(\.displayName).joined(separator: ", "))
                    if let m = a.metadata?.minimumSystemVersion { KeyValueRow("Requires macOS", m) }
                    KeyValueRow("Signature", a.signature?.summary ?? "Not checked")
                    if !a.existingCopies.isEmpty {
                        KeyValueRow("Already installed", a.existingCopies.map(\.path).joined(separator: "\n"))
                    }
                    if targetExists(url) {
                        Toggle("Replace the existing version (it is backed up until verification passes)", isOn: $state.options.replaceExisting)
                    }
                }
            }
        case .package(let url):
            if let p = analysis.packages.first(where: { $0.url == url }) {
                Section_(title: "Installer package") {
                    KeyValueRow("Signature", p.signature.summary)
                    if let a = p.signature.authority { KeyValueRow("Signed by", a) }
                    KeyValueRow("Payload", p.payloadCount > 0 ? "\(p.payloadCount) items (e.g. \(p.payloadSample.prefix(3).joined(separator: ", ")))" : "Not listed")
                }
            }
        case .project(let p):
            Section_(title: "Project") {
                KeyValueRow("Type", p.kind.displayName)
                KeyValueRow("Main file", p.mainFile?.lastPathComponent ?? "—")
                KeyValueRow("Confidence", p.confidence.rawValue.capitalized)
                KeyValueRow("Evidence", p.indicators.joined(separator: "; "))
                KeyValueRow("Build system", p.requiredTools.joined(separator: ", "))
                if let n = p.note { Text(n).font(.callout).foregroundStyle(.secondary) }
                if p.kind.isBuildable {
                    if let l = state.listing, p.kind != .swiftPackage {
                        Picker("Scheme", selection: Binding(get: { state.options.scheme ?? l.schemes.first ?? "" }, set: { state.options.scheme = $0 })) {
                            ForEach(l.schemes, id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Configuration", selection: $state.options.configuration) {
                            ForEach(l.configurations.isEmpty ? ["Release", "Debug"] : l.configurations, id: \.self) { Text($0).tag($0) }
                        }
                    } else if let e = state.listingError { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    else if p.kind == .xcodeGen { Text("Schemes are discovered after the Xcode project is generated.").font(.caption).foregroundStyle(.secondary) }
                    Toggle("Run tests before installing", isOn: $state.options.runTests)
                    if p.needsNetwork { Toggle("Allow network access to fetch dependencies", isOn: $state.options.allowNetwork) }
                }
            }
        case .script(let url):
            if let r = analysis.scripts.first(where: { $0.url == url }) {
                Section_(title: "Script review") {
                    KeyValueRow("Script", url.lastPathComponent)
                    KeyValueRow("Length", "\(r.lineCount) lines")
                    if r.findings.isEmpty { Label("No risky operations detected by the static check (this is not a guarantee).", systemImage: "checkmark.shield") }
                    ForEach(r.findings) { FindingRow(f: $0) }
                    Button("Read the script") { NSWorkspace.shared.open(url) }
                    Toggle("I have reviewed this script and approve running it", isOn: $state.scriptApproved)
                    if r.usesNetwork { Toggle("Allow it to use the network", isOn: $state.options.allowNetwork) }
                    if r.requiresStrongConfirmation { Toggle("I understand it contains high-risk operations", isOn: $state.criticalAcknowledged).tint(.red) }
                }
            }
        }
    }

    private var destination: some View {
        @Bindable var state = state
        return Group {
            if !isPackageOrScript {
                Section_(title: "Install location") {
                    HStack {
                        Picker("", selection: Binding(get: { state.options.destination.path }, set: { state.options.destination = URL(fileURLWithPath: $0, isDirectory: true) })) {
                            Text("~/Applications (no password needed)").tag(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path)
                            Text("/Applications").tag("/Applications")
                            if ![FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path, "/Applications"].contains(state.options.destination.path) {
                                Text(state.options.destination.path).tag(state.options.destination.path)
                            }
                        }.labelsHidden()
                        Button("Other…") {
                            let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                            if p.runModal() == .OK, let u = p.url { state.options.destination = u }
                        }
                    }
                }
            }
        }
    }

    private var changes: some View {
        Section_(title: "What will change on your Mac") { Text(changeSummary).foregroundStyle(.secondary) }
    }

    private var toolsSection: some View {
        Section_(title: "Required tools") {
            ForEach(analysis.dependencies) { d in
                VStack(alignment: .leading, spacing: 2) {
                    Label(d.tool + (d.found ? "" : " — missing"), systemImage: d.found ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(d.found ? Color.primary : Color.red)
                    if !d.found { Text("\(d.why) \(d.installHint)").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private var actions: some View {
        HStack {
            Button("Cancel") { state.finishAndContinue() }
            Spacer()
            if let reason = blockedReason { Text(reason).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
            Button(primaryTitle) { state.run() }.buttonStyle(.borderedProminent).controlSize(.large).disabled(blockedReason != nil || state.chosen == nil)
        }
    }

    // MARK: Logic
    private var isPackageOrScript: Bool {
        switch state.chosen { case .package?, .script?: return true; default: return false }
    }
    private func targetExists(_ app: URL) -> Bool {
        FileManager.default.fileExists(atPath: state.options.destination.appendingPathComponent(app.lastPathComponent).path)
    }
    private func label(_ c: InstallCandidate) -> String {
        switch c {
        case .app(let u): return "Install \(u.lastPathComponent)"
        case .package(let u): return "Open \(u.lastPathComponent) in macOS Installer"
        case .project(let p): return "\(p.kind.displayName): \(p.mainFile?.lastPathComponent ?? p.root.lastPathComponent)"
        case .script(let u): return "Run script \(u.lastPathComponent) (reviewed)"
        }
    }
    private var primaryTitle: String {
        switch state.chosen {
        case .project(let p)?: return p.kind.isBuildable ? "Build and Install" : "Not Supported"
        case .package?: return "Open Installer"
        case .script?: return "Run Script"
        default: return "Install"
        }
    }
    private var blockedReason: String? {
        switch state.chosen {
        case .project(let p)?:
            if !p.kind.isBuildable { return "DropInstall doesn't invent build steps for \(p.kind.displayName)s." }
            let missing = analysis.dependencies.filter { !$0.found && p.requiredTools.contains($0.tool) }
            if !missing.isEmpty { return "Missing: \(missing.map(\.tool).joined(separator: ", "))" }
            if p.needsNetwork && !state.options.allowNetwork { return "Approve network access to continue." }
            if p.kind != .xcodeGen && p.kind != .swiftPackage && state.listing == nil && state.listingError == nil { return "Reading project configuration…" }
            return nil
        case .script(let u)?:
            guard let r = analysis.scripts.first(where: { $0.url == u }) else { return "Script not reviewed." }
            if !state.scriptApproved { return "Approve the script to run it." }
            if r.usesNetwork && !state.options.allowNetwork { return "Approve network access, or the script can't run." }
            if r.requiresStrongConfirmation && !state.criticalAcknowledged { return "Acknowledge the high-risk operations." }
            return nil
        case .app(let u)?:
            if let a = analysis.apps.first(where: { $0.url == u }), a.metadata == nil { return "This isn't a valid application bundle." }
            if targetExists(u) && !state.options.replaceExisting { return "An app with this name is already installed. Choose Replace to continue." }
            return nil
        default: return nil
        }
    }
    private var changeSummary: String {
        let dest = state.options.destination.path
        switch state.chosen {
        case .app(let u)?:
            return "Copies \(u.lastPathComponent) into \(dest). Any existing copy is moved aside first and only deleted once the new one passes verification; if anything fails it is restored. Nothing else is modified."
        case .package?:
            return "Opens the package in the macOS Installer. Installer asks for your permission and decides what gets installed; DropInstall never uses sudo. Afterwards it checks for a new package receipt."
        case .project(let p)?:
            return "Builds in a private temporary folder, then installs the resulting app into \(dest) as described above. " + (p.kind == .xcodeGen ? "xcodegen will write a generated .xcodeproj into the project folder. " : "") + (p.needsNetwork ? "Dependencies are downloaded only because you allowed network access." : "No network access is used.")
        case .script(let u)?:
            return "Runs \(u.lastPathComponent) with /bin/bash from its own folder. It can do anything its commands do, which is why it needs your approval. DropInstall will then look for apps it changed."
        case nil: return "Nothing selected."
        }
    }
}

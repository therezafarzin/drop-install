import SwiftUI
import AppKit
import DropInstallCore

struct LibraryView: View {
    @Environment(AppState.self) private var state
    @State private var toRemove: InstalledApp?
    @State private var detail: InstalledApp?

    var body: some View {
        Group {
            if state.library.isEmpty {
                ContentUnavailableView("No applications yet", systemImage: "app.badge.checkmark",
                                       description: Text("Apps installed and verified by DropInstall appear here."))
            } else {
                List(state.library) { app in
                    let present = state.appExists(app)
                    HStack(spacing: 12) {
                        AppIconView(path: app.path.path, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.headline)
                            Text("\(app.version) · \(app.path.deletingLastPathComponent().path)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if !present { Text("Not found at this location").font(.caption).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Text(app.installedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                        Button("Open") { state.open(app) }.disabled(!present)
                        Menu {
                            Button("Reveal in Finder") { state.reveal(app.path) }.disabled(!present)
                            Button("Details") { detail = app }
                            Button("Reinstall") { state.reinstall(sourcePath: state.history.first { $0.sourceName == app.sourceName }?.sourcePath) }
                            Divider()
                            if present { Button("Move to Trash…", role: .destructive) { toRemove = app } }
                            else { Button("Remove from list") { Task { await state.forget(app) } } }
                        } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                    }.padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Applications")
        .confirmationDialog("Move \(toRemove?.name ?? "") to the Trash?", isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } }), titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { if let a = toRemove { Task { await state.remove(a) } } }
        } message: { Text("Only the app DropInstall installed is removed. Its settings and data are left untouched.") }
        .sheet(item: $detail) { a in
            VStack(alignment: .leading, spacing: 10) {
                Text(a.name).font(.title2.weight(.semibold))
                KeyValueRow("Bundle ID", a.bundleID); KeyValueRow("Version", a.version + (a.build.map { " (\($0))" } ?? ""))
                KeyValueRow("Path", a.path.path); KeyValueRow("Installed", a.installedAt.formatted())
                KeyValueRow("Source", a.sourceName)
                KeyValueRow("Architecture", a.architectures.map(\.rawValue).joined(separator: ", "))
                if let s = a.signatureSummary { KeyValueRow("Signature", s) }
                HStack { Spacer(); Button("Done") { detail = nil } }
            }.padding(24).frame(width: 520)
        }
    }
}

struct ActivityView: View {
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var filter: OperationOutcome?
    @State private var report: OperationReport?

    var rows: [HistoryEntry] {
        state.history.filter { e in
            (filter == nil || e.outcome == filter) &&
            (query.isEmpty || e.sourceName.localizedCaseInsensitiveContains(query) || e.operationType.localizedCaseInsensitiveContains(query)
             || (e.projectKind?.displayName.localizedCaseInsensitiveContains(query) ?? false))
        }
    }

    var body: some View {
        Group {
            if state.history.isEmpty {
                ContentUnavailableView("No activity yet", systemImage: "clock.arrow.circlepath", description: Text("Every installation and build is recorded here with its report."))
            } else {
                List(rows) { e in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: e.outcome == .success ? "checkmark.circle.fill" : e.outcome == .failed ? "xmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(e.outcome == .success ? .green : e.outcome == .failed ? .red : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.sourceName).font(.headline)
                            Text("\(e.operationType) · \(e.projectKind?.displayName ?? e.fileKind.displayName) · \(durationString(e.duration))").font(.caption).foregroundStyle(.secondary)
                            Text("Build: \(e.buildResult.rawValue) · Install: \(e.installResult.rawValue)").font(.caption).foregroundStyle(.secondary)
                            if let err = e.errors.first { Text(err).font(.caption).foregroundStyle(.red).lineLimit(2) }
                        }
                        Spacer()
                        Text(e.timestamp.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        Button("Report") { report = state.report(at: e.reportPath) }.disabled(e.reportPath == nil)
                    }.padding(.vertical, 3)
                }
            }
        }
        .searchable(text: $query, prompt: "Search activity")
        .toolbar { ToolbarItem { Picker("Outcome", selection: $filter) {
            Text("All").tag(OperationOutcome?.none)
            Text("Succeeded").tag(OperationOutcome?.some(.success)); Text("Failed").tag(OperationOutcome?.some(.failed))
        }.pickerStyle(.menu) } }
        .sheet(item: Binding(get: { report.map { IdentifiedReport(report: $0) } }, set: { if $0 == nil { report = nil } })) { ReportSheet(report: $0.report) }
        .navigationTitle("Activity")
    }
}

struct IdentifiedReport: Identifiable { let report: OperationReport; var id: UUID { report.id } }

struct ProjectsView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        Group {
            if state.recentProjects.isEmpty {
                ContentUnavailableView("No projects yet", systemImage: "hammer", description: Text("Folders and archives containing source projects you open are listed here."))
            } else {
                List(state.recentProjects, id: \.self) { u in
                    HStack {
                        AppIconView(path: u.path, size: 32)
                        VStack(alignment: .leading) { Text(u.lastPathComponent).font(.headline); Text(u.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Reveal") { state.reveal(u) }
                        Button("Open") { state.handleDrop([u]) }.buttonStyle(.borderedProminent).disabled(!FileManager.default.fileExists(atPath: u.path))
                    }
                }
            }
        }.navigationTitle("Projects")
    }
}

struct DiagnosticsView: View {
    @Environment(AppState.self) private var state
    var body: some View {
        let sys = ReportGenerator.systemInfo()
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Section_(title: "System") {
                    KeyValueRow("macOS", sys.macOS); KeyValueRow("Architecture", sys.arch.displayName)
                    KeyValueRow("Xcode", state.xcodeInfo.isEmpty ? "Not found" : state.xcodeInfo)
                }
                Section_(title: "Developer tools") {
                    Text("DropInstall never installs these for you. Only tools a project needs are mandatory.").font(.caption).foregroundStyle(.secondary)
                    ForEach(state.dependencies) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(d.tool + (d.found ? " — " + (d.version ?? "found") : " — not found"), systemImage: d.found ? "checkmark.circle.fill" : "minus.circle")
                                .foregroundStyle(d.found ? Color.primary : Color.secondary)
                            if !d.found { Text("\(d.why) \(d.installHint)").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                HStack {
                    Button("Refresh") { Task { state.dependencies = await DependencyInspector.inspect() } }
                    Button("Copy Diagnostics") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(state.diagnosticsText(), forType: .string) }
                    Button("Open Report Folder") { try? FileManager.default.createDirectory(at: state.reportsFolder, withIntermediateDirectories: true); NSWorkspace.shared.open(state.reportsFolder) }
                }
            }.padding(32).frame(maxWidth: 760, alignment: .leading)
        }.navigationTitle("Diagnostics")
    }
}

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var confirmClear = false
    var body: some View {
        @Bindable var state = state
        Form {
            Section("Installation") {
                Picker("Default destination", selection: $state.settings.destination) {
                    Text("~/Applications").tag(InstallSettings.Destination.userApplications)
                    Text("/Applications").tag(InstallSettings.Destination.applications)
                }
                Toggle("Require apps to be code-signed", isOn: $state.settings.requireValidSignature)
                Toggle("Clean up temporary files automatically", isOn: $state.settings.autoCleanup)
                HStack {
                    Text("Temporary workspace"); Spacer()
                    Text(state.settings.customWorkspace ?? "System default").foregroundStyle(.secondary).lineLimit(1)
                    Button("Choose…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                        if p.runModal() == .OK { state.settings.customWorkspace = p.url?.path }
                    }
                    if state.settings.customWorkspace != nil { Button("Reset") { state.settings.customWorkspace = nil } }
                }
            }
            Section("Building") {
                Picker("Configuration", selection: $state.settings.buildConfiguration) { Text("Release").tag("Release"); Text("Debug").tag("Debug") }
                Toggle("Run tests before installing", isOn: $state.settings.runTests)
                Stepper("Maximum parallel build jobs: \(state.settings.maxJobs)", value: $state.settings.maxJobs, in: 1...ProcessInfo.processInfo.activeProcessorCount)
            }
            Section("General") {
                Picker("Appearance", selection: $state.settings.appearance) { ForEach(InstallSettings.Appearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }
                Toggle("Notify when an installation finishes", isOn: $state.settings.notifications)
                    .onChange(of: state.settings.notifications) { _, on in if on { state.requestNotificationPermission() } }
                Picker("Logging", selection: $state.settings.logLevel) { Text("Normal").tag(InstallSettings.LogLevel.normal); Text("Verbose").tag(InstallSettings.LogLevel.verbose) }
            }
            Section("History") {
                Button("Clear Installation History…", role: .destructive) { confirmClear = true }
                    .confirmationDialog("Clear all history?", isPresented: $confirmClear) { Button("Clear History", role: .destructive) { Task { await state.clearHistory() } } }
                    message: { Text("Installed applications are not affected.") }
            }
        }
        .formStyle(.grouped).navigationTitle("Settings")
    }
}

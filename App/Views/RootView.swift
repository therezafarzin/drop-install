import SwiftUI
import DropInstallCore

struct RootView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $state.selection) { item in
                Label(item.title, systemImage: item.icon).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) {
                if case .analyzing = state.phase { activityPill } else if case .running = state.phase { activityPill }
            }
        } detail: {
            switch state.selection ?? .overview {
            case .overview: DashboardView()
            case .install: InstallFlowView()
            case .activity: ActivityView()
            case .applications: LibraryView()
            case .projects: ProjectsView()
            case .diagnostics: DiagnosticsView()
            case .settings: SettingsView()
            }
        }
        .frame(minWidth: 960, minHeight: 640)
        .fileImporter(isPresented: $state.showImporter, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { state.handleDrop(urls) }
        }
        .preferredColorScheme(state.settings.appearance == .light ? .light : state.settings.appearance == .dark ? .dark : nil)
    }

    private var activityPill: some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(state.stage.title).font(.caption) }
            .padding(8).frame(maxWidth: .infinity).background(.thinMaterial)
            .onTapGesture { state.selection = .install }
    }
}

struct DashboardView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("DropInstall").font(.system(size: 30, weight: .semibold, design: .rounded))
                    Text("Drop → Inspect → Review → Install → Verify").foregroundStyle(.secondary)
                }
                DropZone()
                switch state.phase {
                case .analyzing, .running:
                    Button { state.selection = .install } label: { Label("In progress: \(state.stage.title) — \(state.stageDetail)", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(.bordered)
                case .review, .finished, .failed:
                    Button { state.selection = .install } label: { Label("Return to current item", systemImage: "arrow.right.circle") }.buttonStyle(.bordered)
                case .idle: EmptyView()
                }
                HStack(alignment: .top, spacing: 32) {
                    Section_(title: "Recent installations") {
                        if state.history.isEmpty { Text("Nothing installed yet.").foregroundStyle(.secondary) }
                        ForEach(state.history.prefix(5)) { e in
                            HStack {
                                Image(systemName: e.outcome == .success ? "checkmark.circle.fill" : e.outcome == .failed ? "xmark.circle.fill" : "circle.dashed")
                                    .foregroundStyle(e.outcome == .success ? .green : e.outcome == .failed ? .red : .secondary)
                                Text(e.sourceName).lineLimit(1)
                                Spacer()
                                Text(e.timestamp, style: .relative).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section_(title: "Recent projects") {
                        if state.recentProjects.isEmpty { Text("Project folders you open appear here.").foregroundStyle(.secondary) }
                        ForEach(state.recentProjects.prefix(5), id: \.self) { u in
                            Button { state.handleDrop([u]) } label: { Label(u.lastPathComponent, systemImage: "folder") }.buttonStyle(.plain)
                        }
                    }
                }
                Divider()
                HStack(spacing: 28) {
                    stat("\(state.library.count)", "managed apps")
                    stat("\(state.history.filter { $0.outcome == .success }.count)", "successful installs")
                    stat("\(state.history.filter { $0.outcome == .failed }.count)", "failures")
                }
                Label("Tip: dropping several items queues them; each is reviewed before anything changes.", systemImage: "lightbulb")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(32).frame(maxWidth: 860).frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }

    private func stat(_ v: String, _ label: String) -> some View {
        VStack(alignment: .leading) { Text(v).font(.title2.weight(.semibold)); Text(label).font(.caption).foregroundStyle(.secondary) }
    }
}

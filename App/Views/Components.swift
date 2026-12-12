import SwiftUI
import AppKit
import DropInstallCore

struct DropZone: View {
    @Environment(AppState.self) private var state
    @State private var targeted = false
    var compact = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: targeted ? "arrow.down.circle.fill" : "arrow.down.to.line.compact")
                .font(.system(size: compact ? 34 : 46, weight: .light))
                .foregroundStyle(.tint)
                .symbolRenderingMode(.hierarchical)
            Text(targeted ? "Release to inspect" : "Drop to install")
                .font(.system(compact ? .title3 : .title, design: .rounded, weight: .semibold))
            Text("Apps, disk images, packages, archives or project folders")
                .foregroundStyle(.secondary)
            Button("Choose Files…") { state.showImporter = true }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, minHeight: compact ? 190 : 300)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(targeted ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [8, 6])))
        .dropDestination(for: URL.self) { urls, _ in state.handleDrop(urls); return true } isTargeted: { targeted = $0 }
        .animation(.easeOut(duration: 0.15), value: targeted)
        .accessibilityLabel("Drop files here to install")
    }
}

struct Section_<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct KeyValueRow: View {
    let key: String; let value: String
    init(_ k: String, _ v: String) { key = k; value = v }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            Text(value).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

struct FindingRow: View {
    let f: SecurityFinding
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: f.severity == .critical ? "exclamationmark.octagon.fill" : f.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(f.severity == .critical ? .red : f.severity == .warning ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.message)
                if let s = f.source { Text(s + (f.line.map { " · line \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

struct AppIconView: View {
    let path: String; var size: CGFloat = 56
    var body: some View { Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: size, height: size) }
}

func byteString(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
func durationString(_ t: TimeInterval) -> String { t < 60 ? String(format: "%.1fs", t) : String(format: "%dm %02ds", Int(t) / 60, Int(t) % 60) }

struct ReportSheet: View {
    let report: OperationReport
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var state
    var text: String { ReportGenerator().text(report) }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Report — \(report.sourceName)").font(.headline)
                Spacer()
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
                Button("Export…") {
                    let p = NSSavePanel(); p.nameFieldStringValue = "DropInstall-Report.txt"
                    if p.runModal() == .OK, let u = p.url { try? text.write(to: u, atomically: true, encoding: .utf8) }
                }
                Button("Open Report Folder") { NSWorkspace.shared.open(state.reportsFolder) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding()
            Divider()
            ScrollView { Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
        }
        .frame(minWidth: 760, minHeight: 520)
    }
}

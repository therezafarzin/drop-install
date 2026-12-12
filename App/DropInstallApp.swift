import SwiftUI
import DropInstallCore

@main
struct DropInstallApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(state)
                .onOpenURL { state.handleDrop([$0]) }        // files dropped on the Dock icon / "Open With"
                .task { await state.bootstrap() }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Files to Install…") { state.showImporter = true }.keyboardShortcut("o")
            }
        }
    }
}

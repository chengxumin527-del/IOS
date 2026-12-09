import SwiftUI

@main
struct APKAnalyzerApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(AnalyzerTheme.accent)
                .onOpenURL { store.handleOpenURL($0) }
                .onAppear { store.consumeSharedInbox() }
        }
    }
}

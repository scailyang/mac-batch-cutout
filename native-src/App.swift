import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, openFiles files: [String]) {
        let urls = files.map { URL(fileURLWithPath: $0) }
        Task { @MainActor in BatchStore.shared.addURLs(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct BatchCutoutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("电商批量抠图") {
            ContentView()
                .frame(minWidth: 1020, minHeight: 680)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1360, height: 860)
    }
}

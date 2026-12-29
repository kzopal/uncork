import SwiftUI
import AppKit
import UncorkCore

@main
struct UncorkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Uncork", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 460, minHeight: 360)
                .onAppear { delegate.connect(model) }
        }
        .defaultSize(width: 560, height: 520)
    }
}

/// Receives .exe files opened from Finder, which can arrive before the window exists.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var early: [URL] = []

    func connect(_ model: AppModel) {
        self.model = model
        let files = early
        early = []
        model.open(files)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let model { model.open(urls) } else { early += urls }
    }
}

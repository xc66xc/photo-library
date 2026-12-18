import SwiftUI

@main
struct PhotoLibraryApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var lifecycleDelegate
    @StateObject private var model = PhotoLibraryViewModel()

    var body: some Scene {
        Window("照片库", id: "library") {
            RootView()
                .environmentObject(model)
                .onAppear {
                    lifecycleDelegate.beforeTerminate = {
                        await model.flushPendingStory()
                    }
                }
        }
        .defaultSize(width: 1400, height: 900)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入照片…") {
                    model.chooseAndImport()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(model.isImporting || model.isExporting)
            }
        }
    }
}

final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    var beforeTerminate: (() async -> Void)?
    private var terminationInProgress = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationInProgress, let beforeTerminate else {
            return .terminateNow
        }
        terminationInProgress = true
        Task {
            await beforeTerminate()
            await MainActor.run {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}

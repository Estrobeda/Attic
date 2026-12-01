import SwiftUI
import AppKit

@main
struct AtticApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = CleanupModel()

    var body: some Scene {
        WindowGroup("Attic") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1040, minHeight: 620)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Rescan") { model.scan() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.isScanning)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started with `swift run` instead of from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

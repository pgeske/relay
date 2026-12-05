import AppKit
import SwiftUI

/// Relay: your tasks and pull requests, read from relay's server.
/// Its buttons hand each step to the omp session in charge of the task or PR.
@main
struct RelayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = BoardModel()
    private let zoom = Zoom.shared

    var body: some Scene {
        Window("Relay", id: "board") {
            BoardWindow()
                .environment(model)
                .frame(minWidth: 520, minHeight: 520)
                .relayTheme(.window)
        }
        .defaultSize(width: 1720, height: 980)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Task…") { model.composing = true }
                    .keyboardShortcut("n")
            }
            CommandGroup(before: .toolbar) {
                Button("Tasks") { model.section = .tasks }
                    .keyboardShortcut("1")
                Button("Sessions") { model.showSessions() }
                    .keyboardShortcut("2")
                Button("Pull Requests") { model.section = .all }
                    .keyboardShortcut("3")
                Divider()
                Button("Refresh") { model.refreshNow() }
                    .keyboardShortcut("r")
                Divider()
                Button("Actual Size") { zoom.reset() }
                    .keyboardShortcut("0")
                Button("Zoom In") { zoom.zoomIn() }
                    .keyboardShortcut("+")
                    .disabled(!zoom.canZoomIn)
                Button("Zoom Out") { zoom.zoomOut() }
                    .keyboardShortcut("-")
                    .disabled(!zoom.canZoomOut)
                Divider()
            }
        }
        Settings {
            SettingsView()
                .relayTheme(.window)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        ThemeStore.shared.applyAppAppearance()
    }

    /// The board is the app's one window: closing it quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

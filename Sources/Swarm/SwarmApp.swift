import AppKit
import SwiftUI

@main
struct SwarmApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true

    var body: some Scene {
        Window("Swarm", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 880, minHeight: 480)
        }
        .defaultSize(width: 1280, height: 760)
        .commands { SwarmCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarView()
                .environment(model)
        } label: {
            Image(systemName: model.server.dlSpeed > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.start() }
        if let i = CommandLine.arguments.firstIndex(of: "--selftest-search"), i + 1 < CommandLine.arguments.count {
            let q = CommandLine.arguments[i + 1]
            let viaTor = CommandLine.arguments.contains("--tor")
            Task { @MainActor in await SearchSelfTest.run(q, viaTor: viaTor) }
        }
        // Quit cleanly (and stop the engine) on SIGTERM/SIGINT too.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume()
            signalSources.append(src)
        }
        // Support `swift run` (no bundle): become a regular foreground app.
        if Bundle.main.bundleURL.pathExtension != "app" {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
    }

    /// .torrent files from Finder and magnet: links from browsers.
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls { AppModel.shared.open(url) }
        }
    }

    /// Keep seeding in the background when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.shutdown() }
    }
}

struct SwarmCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Torrent…") {
                openWindow(id: "main")
                model.addSheetPrefill = ""
                model.showAddSheet = true
            }
            .keyboardShortcut("o")
            Button("Add Magnet Link from Clipboard") {
                openWindow(id: "main")
                model.addSheetPrefill = NSPasteboard.general.string(forType: .string) ?? ""
                model.showAddSheet = true
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
        }
        CommandMenu("Torrent") {
            Button("Start") { model.start(model.selection) }
                .keyboardShortcut("r")
                .disabled(model.selection.isEmpty)
            Button("Stop") { model.stop(model.selection) }
                .keyboardShortcut(".")
                .disabled(model.selection.isEmpty)
            Button("Remove…") { model.pendingRemoval = model.selection }
                .keyboardShortcut(.delete)
                .disabled(model.selection.isEmpty)
            Divider()
            Button("Start All") { model.startAll() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Stop All") { model.stopAll() }
                .keyboardShortcut(".", modifiers: [.command, .option])
            Divider()
            Button("Show in Finder") { model.reveal(model.selection) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty)
            Button("Copy Magnet Link") { model.copyMagnets(model.selection) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty)
            Divider()
            Toggle("Alternative Speed Limits", isOn: Binding(get: { model.server.altSpeedEnabled }, set: { _ in model.toggleAltSpeed() }))
                .keyboardShortcut("l", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button(model.showInspector ? "Hide Inspector" : "Show Inspector") { model.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
        }
    }
}

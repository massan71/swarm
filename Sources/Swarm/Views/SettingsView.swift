import AppKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            TransferSettings().tabItem { Label("Transfers", systemImage: "arrow.up.arrow.down") }
            NetworkSettings().tabItem { Label("Network", systemImage: "network") }
            SearchSettings().tabItem { Label("Search", systemImage: "magnifyingglass") }
            PluginSettings().tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
            AssistantSettings().tabItem { Label("AI", systemImage: "sparkles") }
            PrivacySettingsView().tabItem { Label("Privacy", systemImage: "lock.shield") }
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 640)
        .padding(.vertical, 8)
    }
}

/// Binding into one engine preference; every change is saved and applied live.
@MainActor
private func pref<T: Equatable>(_ model: AppModel, _ key: WritableKeyPath<EnginePreferences, T>) -> Binding<T> {
    Binding(get: { model.prefs[keyPath: key] }, set: { v in model.updatePreferences { $0[keyPath: key] = v } })
}

private struct TransferSettings: View {
    @Environment(AppModel.self) private var model
    @State private var choosingFolder = false

    var body: some View {
        Form {
            Section("Downloads") {
                LabeledContent("Save to") {
                    HStack {
                        Text(model.prefs.savePath).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { choosingFolder = true }
                    }
                }
                Toggle("Limit active torrents (queueing)", isOn: pref(model, \.queueing))
                if model.prefs.queueing {
                    Stepper("Max active downloads: \(model.prefs.maxActiveDownloads)", value: pref(model, \.maxActiveDownloads), in: 1...100)
                    Stepper("Max active uploads: \(model.prefs.maxActiveUploads)", value: pref(model, \.maxActiveUploads), in: 1...100)
                    Stepper("Max active torrents: \(model.prefs.maxActiveTorrents)", value: pref(model, \.maxActiveTorrents), in: 1...200)
                }
                Toggle("Stop seeding at ratio", isOn: pref(model, \.stopAtRatio))
                if model.prefs.stopAtRatio {
                    Stepper(String(format: "Ratio: %.1f", model.prefs.maxRatio), value: pref(model, \.maxRatio), in: 0.1...100, step: 0.1)
                }
            }
            Section("Speed limits (KiB/s, 0 = unlimited)") {
                TextField("Download", value: pref(model, \.downloadLimit), format: .number.grouping(.never))
                TextField("Upload", value: pref(model, \.uploadLimit), format: .number.grouping(.never))
            }
            Section("Alternative speed limits (tortoise)") {
                Toggle("Enabled", isOn: pref(model, \.altSpeedEnabled))
                TextField("Download", value: pref(model, \.altDownloadLimit), format: .number.grouping(.never))
                TextField("Upload", value: pref(model, \.altUploadLimit), format: .number.grouping(.never))
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.updatePreferences { $0.savePath = url.path } }
        }
    }
}

private struct NetworkSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Listening") {
                TextField("Port for incoming connections", value: pref(model, \.listenPort), format: .number.grouping(.never))
                Toggle("Use UPnP / NAT-PMP port forwarding", isOn: pref(model, \.upnp))
            }
            Section("Peer discovery") {
                Toggle("DHT (decentralized network)", isOn: pref(model, \.dht))
                Toggle("Local peer discovery", isOn: pref(model, \.lsd))
                Text("Peer exchange (PeX) is always on.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Privacy") {
                Picker("Encryption", selection: pref(model, \.encryption)) {
                    Text("Prefer encryption").tag(0)
                    Text("Require encryption").tag(1)
                    Text("Disable encryption").tag(2)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct GeneralSettings: View {
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true
    @AppStorage("notifyOnComplete") private var notifyOnComplete = true

    var body: some View {
        Form {
            Toggle("Show speeds in the menu bar", isOn: $showMenuBarExtra)
            Toggle("Notify when a download completes", isOn: $notifyOnComplete)
            LabeledContent("Magnet links") {
                Button("Make Swarm the Default") { DefaultHandler.claimMagnetLinks() }
            }
            LabeledContent("Engine data") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppModel.stateDirectory]) }
            }
            Text("Closing the window keeps Swarm seeding in the background. Quit from the menu bar or with ⌘Q.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

enum DefaultHandler {
    static func claimMagnetLinks() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "magnet") { _ in }
    }
}

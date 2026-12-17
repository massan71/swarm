import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ConnectionSettings().tabItem { Label("Connection", systemImage: "network") }
            TransferSettings().tabItem { Label("Transfers", systemImage: "arrow.up.arrow.down") }
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 560)
        .padding(.vertical, 8)
    }
}

private struct ConnectionSettings: View {
    @Environment(AppModel.self) private var model
    @State private var password = ""
    @State private var enginePath = UserDefaults.standard.string(forKey: EngineManager.customPathKey) ?? ""

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Torrent engine", selection: $model.mode) {
                ForEach(AppModel.ConnectionMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)

            if model.mode == .local {
                Section("Built-in engine (qbittorrent-nox)") {
                    LabeledContent("Status", value: engineStatus)
                    if !model.engine.engineVersion.isEmpty { LabeledContent("Version", value: model.engine.engineVersion) }
                    LabeledContent("Binary", value: model.engine.binaryPath ?? "Not found")
                    TextField("Custom engine path", text: $enginePath, prompt: Text("Auto-detect"))
                        .onSubmit { UserDefaults.standard.set(enginePath, forKey: EngineManager.customPathKey) }
                    LabeledContent("Profile") {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([EngineManager.profileDir])
                        }
                    }
                }
                if !model.engine.log.isEmpty {
                    Section("Engine log") {
                        ScrollView {
                            Text(model.engine.log.suffix(40).joined(separator: "\n"))
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 110)
                    }
                }
            } else {
                Section("Remote server") {
                    TextField("Web UI address", text: $model.remoteURL, prompt: Text("http://nas.local:8080"))
                    TextField("Username", text: $model.remoteUser)
                    SecureField("Password", text: $password)
                    Text("Enable “Web User Interface” in qBittorrent’s preferences on the server. The password is stored in your keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                if model.phase == .connected { Label("Connected — qBittorrent \(model.serverVersion)", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Spacer()
                Button("Reconnect") {
                    UserDefaults.standard.set(enginePath, forKey: EngineManager.customPathKey)
                    if model.mode == .remote { Keychain.set(password, account: model.remoteUser) }
                    Task {
                        model.engine.stop(wait: true)
                        await model.connect()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .onAppear { password = Keychain.get(account: model.remoteUser) ?? "" }
    }

    private var engineStatus: String {
        switch model.engine.status {
        case .idle: "Stopped"
        case .notInstalled: "Not installed"
        case .starting: "Starting…"
        case .running(let url): "Running on port \(url.port ?? 0)"
        case .failed(let msg): "Failed: \(msg.components(separatedBy: "\n").first ?? msg)"
        }
    }
}

private struct TransferSettings: View {
    @Environment(AppModel.self) private var model
    @State private var prefs: [String: Any] = [:]
    @State private var loaded = false

    @State private var dlLimit = 0
    @State private var upLimit = 0
    @State private var altDl = 0
    @State private var altUp = 0
    @State private var savePath = ""
    @State private var listenPort = 0
    @State private var maxActiveDownloads = 3
    @State private var maxActiveUploads = 3
    @State private var queueing = true
    @State private var dht = true
    @State private var pex = true
    @State private var lsd = true
    @State private var encryption = 0
    @State private var stopAtRatio = false
    @State private var maxRatio = 2.0

    var body: some View {
        Form {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Section("Speed limits (KiB/s, 0 = unlimited)") {
                    limitRow("Download", $dlLimit)
                    limitRow("Upload", $upLimit)
                    limitRow("Alternative download", $altDl)
                    limitRow("Alternative upload", $altUp)
                }
                Section("Downloads") {
                    TextField("Default save path", text: $savePath)
                    Toggle("Limit active torrents (queueing)", isOn: $queueing)
                    if queueing {
                        Stepper("Max active downloads: \(maxActiveDownloads)", value: $maxActiveDownloads, in: -1...100)
                        Stepper("Max active uploads: \(maxActiveUploads)", value: $maxActiveUploads, in: -1...100)
                    }
                    Toggle("Stop seeding at ratio", isOn: $stopAtRatio)
                    if stopAtRatio {
                        Stepper(String(format: "Ratio: %.1f", maxRatio), value: $maxRatio, in: 0.1...100, step: 0.1)
                    }
                }
                Section("Network") {
                    TextField("Listening port", value: $listenPort, format: .number.grouping(.never))
                    Toggle("DHT (decentralized network)", isOn: $dht)
                    Toggle("Peer exchange (PeX)", isOn: $pex)
                    Toggle("Local peer discovery", isOn: $lsd)
                    Picker("Encryption", selection: $encryption) {
                        Text("Prefer encryption").tag(0)
                        Text("Require encryption").tag(1)
                        Text("Disable encryption").tag(2)
                    }
                }
                HStack {
                    Spacer()
                    Button("Revert") { Task { await load() } }
                    Button("Apply") { apply() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    private func limitRow(_ title: String, _ value: Binding<Int>) -> some View {
        TextField(title, value: value, format: .number.grouping(.never))
    }

    private func load() async {
        guard let client = model.client, let p = try? await client.preferences() else { return }
        prefs = p
        dlLimit = jInt(p["dl_limit"]) / 1024
        upLimit = jInt(p["up_limit"]) / 1024
        altDl = jInt(p["alt_dl_limit"]) / 1024
        altUp = jInt(p["alt_up_limit"]) / 1024
        savePath = jString(p["save_path"])
        listenPort = jInt(p["listen_port"])
        maxActiveDownloads = jInt(p["max_active_downloads"])
        maxActiveUploads = jInt(p["max_active_uploads"])
        queueing = jBool(p["queueing_enabled"])
        dht = jBool(p["dht"])
        pex = jBool(p["pex"])
        lsd = jBool(p["lsd"])
        encryption = jInt(p["encryption"])
        stopAtRatio = jBool(p["max_ratio_enabled"])
        maxRatio = max(0.1, jDouble(p["max_ratio"]))
        loaded = true
    }

    private func apply() {
        let changes: [String: Any] = [
            "dl_limit": max(0, dlLimit) * 1024,
            "up_limit": max(0, upLimit) * 1024,
            "alt_dl_limit": max(0, altDl) * 1024,
            "alt_up_limit": max(0, altUp) * 1024,
            "save_path": savePath,
            "listen_port": listenPort,
            "queueing_enabled": queueing,
            "max_active_downloads": maxActiveDownloads,
            "max_active_uploads": maxActiveUploads,
            "max_ratio_enabled": stopAtRatio,
            "max_ratio": maxRatio,
            "dht": dht,
            "pex": pex,
            "lsd": lsd,
            "encryption": encryption,
        ]
        model.perform("Save preferences") { client in
            try await client.setPreferences(changes)
            await MainActor.run { model.reloadDefaultSavePath() }
        }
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

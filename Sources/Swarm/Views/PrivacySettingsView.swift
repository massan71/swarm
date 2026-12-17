import SwiftUI

// MARK: - Search sources

struct SearchSettings: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        let engine = model.searchEngine
        Form {
            Section {
                ForEach(engine.providers) { p in
                    HStack(alignment: .top) {
                        Toggle(isOn: Binding(get: { p.enabled }, set: { engine.setEnabled(p.id, $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name)
                                Text(p.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        if p.kind == .plugin {
                            Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary).help("qBittorrent plugin")
                        }
                        if !p.isBuiltIn {
                            Spacer()
                            Button(role: .destructive) { engine.removeProvider(p.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .help("Remove this indexer")
                        }
                    }
                }
            } header: {
                Text("Sources")
            } footer: {
                Text("Every enabled source is searched in parallel. Results with the same info-hash are merged, and swarm sizes are checked live on the DHT.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Button("Add Torznab Indexer…") { adding = true }
            } footer: {
                Text("Connect Jackett, Prowlarr or any Torznab-compatible indexer to search the trackers you use. API keys are stored in your keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $adding) { AddIndexerSheet() }
    }
}

private struct AddIndexerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var key = ""
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Torznab Indexer").font(.headline)
            Form {
                TextField("Name", text: $name, prompt: Text("Jackett"))
                TextField("Torznab URL", text: $url, prompt: Text("http://localhost:9117/api/v2.0/indexers/all/results/torznab"))
                SecureField("API key", text: $key)
            }
            if let result {
                Label(result.text, systemImage: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(result.ok ? .green : .red)
                    .font(.caption)
            }
            HStack {
                Button("Test") { test() }.disabled(url.isEmpty || testing)
                if testing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Add") {
                    model.searchEngine.addTorznab(name: name, url: url, apiKey: key)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(url.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func test() {
        testing = true
        result = nil
        let provider = TorznabProvider(name: name, endpoint: url, apiKey: key)
        Task {
            do {
                try await provider.test()
                result = (true, "Connected.")
            } catch {
                result = (false, error.localizedDescription)
            }
            testing = false
        }
    }
}

// MARK: - Privacy

@MainActor
private func privacy<T: Equatable>(_ model: AppModel, _ key: WritableKeyPath<PrivacySettings, T>) -> Binding<T> {
    Binding(get: { model.privacy[keyPath: key] }, set: { v in model.updatePrivacy { $0[keyPath: key] = v } })
}

struct PrivacySettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var interfaces = NetworkInterface.all()
    @State private var password = ""
    @State private var showTorLog = false

    private var preset: VPNPreset? { VPNPreset.find(model.privacy.vpnPreset) }

    var body: some View {
        Form {
            torSection
            vpnSection
            if model.privacy.vpnPreset == VPNPreset.custom || preset.map(isProxy) == true { proxySection }
            if model.privacy.vpnPreset == VPNPreset.custom || preset.map(isProxy) == false { interfaceSection }
            Section {
                Toggle("Anonymous mode", isOn: privacy(model, \.anonymousMode))
            } footer: {
                Text("Hides the client name and version from peers and trackers and doesn’t send your local IP address. Some private trackers reject anonymous clients.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            password = model.privacy.proxyPassword
            interfaces = NetworkInterface.all()
        }
        .sheet(isPresented: $showTorLog) { TorLogSheet() }
    }

    // MARK: Tor

    private var torSection: some View {
        Section {
            Toggle("Route search through Tor", isOn: privacy(model, \.torForSearch))
            if model.privacy.torForSearch {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        switch model.tor.state {
                        case .starting(let p):
                            ProgressView(value: Double(p), total: 100).frame(width: 90)
                            Text("Connecting \(p)%")
                        case .ready:
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text("Connected")
                        case .failed(let m):
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                            Text(m).lineLimit(2)
                        case .off:
                            Text("Off")
                        }
                        Button("Log…") { showTorLog = true }.buttonStyle(.borderless)
                    }
                }
                if case .failed = model.tor.state {
                    Button("Restart Tor") { model.tor.start() }
                }
            }
        } header: {
            Text("Search privacy")
        } footer: {
            Text("Swarm runs its own Tor client. Searches, catalogue updates and .torrent downloads go through Tor, so search sites and indexers never see your IP address; nothing is sent until Tor is connected. Indexers on your own network connect directly. Torrent transfers themselves don’t use Tor: BitTorrent over Tor is slow, harms the Tor network and leaks your address through DHT and peer exchange. Use a VPN below for transfers.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: VPN provider

    private func isProxy(_ p: VPNPreset) -> Bool {
        if case .socks5 = p.method { return true }
        return false
    }

    private var vpnSection: some View {
        Section {
            Picker("Provider", selection: Binding(get: { model.privacy.vpnPreset }, set: choosePreset)) {
                Text("None").tag("")
                Section("SOCKS5 proxy (no app needed)") {
                    ForEach(VPNPreset.all.filter(isProxy)) { Text($0.name).tag($0.id) }
                }
                Section("VPN app (bind to tunnel)") {
                    ForEach(VPNPreset.all.filter { !isProxy($0) }) { Text($0.name).tag($0.id) }
                }
                Divider()
                Text("Custom…").tag(VPNPreset.custom)
            }
            if let preset {
                Text(preset.credentialsNote).font(.caption).foregroundStyle(.secondary)
                if let docs = preset.docs { Link("\(preset.name) setup guide", destination: docs).font(.caption) }
            }
            if let status = model.peerPrivacyStatus {
                Label(status.text, systemImage: status.ok ? "lock.shield.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(status.ok ? .green : .red)
            }
        } header: {
            Text("Transfer privacy (VPN)")
        } footer: {
            Text("Providers with a SOCKS5 proxy send only torrent traffic through the VPN. For the others, connect the provider’s app and Swarm binds to its tunnel: if the VPN drops, transfers stop instead of leaking your address.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func choosePreset(_ id: String) {
        model.updatePrivacy { p in
            p.vpnPreset = id
            switch VPNPreset.find(id)?.method {
            case .socks5(let host, let port, _):
                p.proxyType = .socks5
                p.proxyHost = host
                p.proxyPort = port
                p.bindInterface = ""
            case .tunnel:
                p.proxyType = .none
                p.bindInterface = NetworkInterface.automaticVPN
            case nil:
                if id.isEmpty {
                    p.proxyType = .none
                    p.bindInterface = ""
                }
            }
        }
        interfaces = NetworkInterface.all()
    }

    // MARK: Proxy

    private var proxySection: some View {
        Section("Proxy for peers and trackers") {
            if model.privacy.vpnPreset == VPNPreset.custom {
                Picker("Type", selection: privacy(model, \.proxyType)) {
                    ForEach(PrivacySettings.ProxyType.allCases) { Text($0.title).tag($0) }
                }
            }
            if case .socks5(_, _, let servers) = preset?.method, servers.count > 1 {
                Picker("Server", selection: privacy(model, \.proxyHost)) {
                    ForEach(servers, id: \.self) { Text($0).tag($0) }
                }
            } else {
                TextField("Host", text: privacy(model, \.proxyHost))
            }
            TextField("Port", value: privacy(model, \.proxyPort), format: .number.grouping(.never))
            TextField("Username", text: privacy(model, \.proxyUsername))
            SecureField("Password", text: $password)
                .onSubmit(savePassword)
                .onChange(of: password) { savePassword() }
            Toggle(isOn: privacy(model, \.proxyForSearch)) {
                Text("Use this proxy for search too")
                Text("Sources, qBittorrent plugins and Ollama Cloud go through the proxy when Tor is off, so search sites see the VPN's address, not yours.")
            }
        }
    }

    private func savePassword() {
        guard password != model.privacy.proxyPassword else { return }
        model.privacy.proxyPassword = password
        model.reapplyPrivacy()
    }

    // MARK: Interface binding

    private var interfaceSection: some View {
        Section {
            Picker("Network interface", selection: privacy(model, \.bindInterface)) {
                Text("Any interface").tag("")
                Text("Automatic (VPN tunnel)").tag(NetworkInterface.automaticVPN)
                Divider()
                ForEach(interfaces) { i in
                    Text("\(i.name)\(i.isLikelyVPN ? " (VPN)" : "") · \(i.addresses.first ?? "")").tag(i.name)
                }
                if !model.privacy.bindInterface.isEmpty,
                   model.privacy.bindInterface != NetworkInterface.automaticVPN,
                   !interfaces.contains(where: { $0.name == model.privacy.bindInterface }) {
                    Text("\(model.privacy.bindInterface) (not connected)").tag(model.privacy.bindInterface)
                }
            }
            Button("Refresh Interfaces") { interfaces = NetworkInterface.all() }
                .buttonStyle(.borderless)
        } header: {
            Text("Kill switch")
        } footer: {
            Text("Bound to an interface, Swarm can only connect through it. “Automatic” follows whichever VPN tunnel is up.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct TorLogSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading) {
            Text("Tor log").font(.headline)
            ScrollView {
                Text(model.tor.log.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 300)
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 620)
    }
}

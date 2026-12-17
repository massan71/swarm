import SwiftUI
import UniformTypeIdentifiers

// MARK: - qBittorrent plugins

struct PluginSettings: View {
    @Environment(AppModel.self) private var model
    @State private var python: PythonLocator.Found?
    @State private var checkingPython = true
    @State private var pythonPath = UserDefaults.standard.string(forKey: PythonLocator.overrideKey) ?? ""
    @State private var importing = false
    @State private var addingURL = false
    @State private var choosingFile = false
    @State private var busy = false
    @State private var message: (text: String, ok: Bool)?

    var body: some View {
        let engine = model.searchEngine
        Form {
            Section {
                if checkingPython {
                    HStack { ProgressView().controlSize(.small); Text("Looking for Python…") }
                } else if let python {
                    Label("Python \(python.version) at \(python.path)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("Python 3.13 or later wasn't found. Install it with Homebrew (brew install python) or from python.org.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                HStack {
                    TextField("Python path (optional)", text: $pythonPath, prompt: Text("Found automatically"))
                    Button("Check") { savePythonPath() }
                }
            } header: {
                Text("Python")
            } footer: {
                Text("qBittorrent plugins are Python scripts, so like qBittorrent, Swarm needs Python to run them.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Installed plugins") {
                if engine.plugins.isEmpty {
                    Text("No plugins yet. Import the ones you use in qBittorrent, or install one from a URL or file.")
                        .foregroundStyle(.secondary)
                }
                ForEach(engine.plugins) { p in
                    HStack(alignment: .top) {
                        Toggle(isOn: Binding(get: { p.enabled }, set: { engine.setEnabled(p.id, $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(p.name)  ").bold() + Text("v\(p.pluginVersion ?? "?")").foregroundStyle(.secondary)
                                Text(details(p)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer()
                        Button(role: .destructive) { engine.removeProvider(p.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Remove this plugin")
                    }
                }
            }

            Section {
                HStack {
                    Button("Import from qBittorrent…") { importing = true }
                        .disabled(engine.qBittorrentPlugins().isEmpty)
                    Button("Install from URL…") { addingURL = true }
                    Button("Install from File…") { choosingFile = true }
                    Spacer()
                    Button("Check for Updates") { checkUpdates() }.disabled(engine.plugins.isEmpty || busy)
                }
                if busy { ProgressView().controlSize(.small) }
                if let message {
                    Label(message.text, systemImage: message.ok ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(message.ok ? Color.secondary : Color.orange)
                        .font(.caption)
                }
            } footer: {
                Text("Plugins are programs that run on your Mac with your permissions, so install only plugins you trust and that you're allowed to use. Each runs in its own process with Swarm's privacy settings applied first: through Tor or the VPN proxy when those are on, with no direct connections or local DNS lookups, and paused while the VPN is down.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await findPython() }
        .sheet(isPresented: $importing) { ImportPluginsSheet { msg in message = msg } }
        .sheet(isPresented: $addingURL) { PluginURLSheet { msg in message = msg } }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [UTType(filenameExtension: "py") ?? .plainText]) { result in
            guard case .success(let url) = result else { return }
            install(url)
        }
    }

    private func details(_ p: ProviderConfig) -> String {
        var parts: [String] = []
        if let site = p.pluginSite, !site.isEmpty { parts.append(site) }
        if let cats = p.pluginCategories, !cats.isEmpty { parts.append(cats.joined(separator: ", ")) }
        switch p.pluginSource {
        case "qbittorrent": parts.append("from qBittorrent")
        case "file": parts.append("from a file")
        case let s?: parts.append(s)
        case nil: break
        }
        return parts.joined(separator: " · ")
    }

    private func findPython() async {
        checkingPython = true
        PluginRunner.resetPython()
        python = await Task.detached { PythonLocator.find() }.value
        checkingPython = false
    }

    private func savePythonPath() {
        let path = pythonPath.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(path.isEmpty ? nil : path, forKey: PythonLocator.overrideKey)
        Task { await findPython() }
    }

    private func install(_ url: URL) {
        busy = true
        Task {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let p = try await model.searchEngine.installPlugin(from: url)
                message = ("Installed \(p.name) \(p.pluginVersion ?? "").", true)
            } catch {
                message = (error.localizedDescription, false)
            }
            busy = false
        }
    }

    private func checkUpdates() {
        busy = true
        Task {
            let r = await model.searchEngine.updatePlugins()
            if !r.failed.isEmpty {
                message = (r.failed.map { "\($0.key): \($0.value)" }.joined(separator: "; "), false)
            } else {
                message = (r.updated.isEmpty ? "All plugins are up to date." : "Updated \(r.updated.joined(separator: ", ")).", true)
            }
            busy = false
        }
    }
}

/// Pick plugins from the local qBittorrent install.
private struct ImportPluginsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var done: ((text: String, ok: Bool)) -> Void
    @State private var chosen: Set<String> = []
    @State private var working = false

    var body: some View {
        let available = model.searchEngine.qBittorrentPlugins()
        VStack(alignment: .leading, spacing: 12) {
            Text("Import from qBittorrent").font(.headline)
            Text("These plugins are installed in qBittorrent on this Mac. Swarm copies the ones you choose, with their settings files, and runs them with its own privacy settings.")
                .font(.caption).foregroundStyle(.secondary)
            List(available) { q in
                Toggle(isOn: Binding(get: { chosen.contains(q.module) }, set: { on in
                    if on { chosen.insert(q.module) } else { chosen.remove(q.module) }
                })) {
                    HStack {
                        Text(q.module)
                        Spacer()
                        Text("v\(q.version)").foregroundStyle(.secondary)
                        if let installed = q.installed {
                            Text(installed == q.version ? "installed" : "installed v\(installed)")
                                .font(.caption).foregroundStyle(.green)
                        }
                    }
                }
            }
            .frame(height: 240)
            HStack {
                Button("Select All") { chosen = Set(available.map(\.module)) }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                Button("Import \(chosen.count)") {
                    working = true
                    Task {
                        let errors = await model.searchEngine.importFromQBittorrent(chosen.sorted())
                        working = false
                        if errors.isEmpty {
                            done(("Imported \(chosen.count) plugin\(chosen.count == 1 ? "" : "s") from qBittorrent.", true))
                        } else {
                            done((errors.map { "\($0.key): \($0.value)" }.joined(separator: "; "), false))
                        }
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

private struct PluginURLSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var done: ((text: String, ok: Bool)) -> Void
    @State private var url = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Install Plugin from URL").font(.headline)
            TextField("https://…/plugin.py", text: $url)
                .textFieldStyle(.roundedBorder)
            Text("The address of a qBittorrent search plugin (.py). Swarm checks it loads before keeping it, and “Check for Updates” downloads newer versions from the same address.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }
                Button("Install") {
                    guard let u = URL(string: url.trimmingCharacters(in: .whitespaces)), u.scheme?.hasPrefix("http") == true else {
                        error = "Enter an http or https address."; return
                    }
                    working = true
                    Task {
                        do {
                            let p = try await model.searchEngine.installPlugin(from: u)
                            done(("Installed \(p.name) \(p.pluginVersion ?? "").", true))
                            dismiss()
                        } catch let e {
                            error = e.localizedDescription
                        }
                        working = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(url.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - Ollama

struct AssistantSettings: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var customEndpoint = ""
    @State private var testing = false
    @State private var status: (text: String, ok: Bool)?

    private enum Endpoint: String, CaseIterable, Identifiable {
        case cloud, local, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cloud: "Ollama Cloud (API key)"
            case .local: "Ollama on this Mac"
            case .custom: "Other Ollama server"
            }
        }
    }

    var body: some View {
        let assistant = model.searchEngine.assistant
        let s = assistant.settings
        Form {
            Section {
                Toggle(isOn: binding(\.enabled)) {
                    Text("Use Ollama to improve search")
                    Text("Understands plain-language requests and re-ranks results with a language model.")
                }
            }

            Section("Ollama") {
                Picker("Server", selection: Binding(get: { endpointKind(s.endpoint) }, set: { kind in
                    switch kind {
                    case .cloud: assistant.update { $0.endpoint = SearchAssistant.cloudEndpoint }
                    case .local: assistant.update { $0.endpoint = SearchAssistant.localEndpoint }
                    case .custom: assistant.update { $0.endpoint = customEndpoint.isEmpty ? "http://" : customEndpoint }
                    }
                    status = nil
                })) {
                    ForEach(Endpoint.allCases) { Text($0.title).tag($0) }
                }
                if endpointKind(s.endpoint) == .custom {
                    TextField("Address", text: $customEndpoint, prompt: Text("http://192.168.1.10:11434"))
                        .onSubmit { assistant.update { $0.endpoint = customEndpoint } }
                }
                if assistant.isCloud {
                    SecureField("API key", text: $apiKey)
                        .onChange(of: apiKey) { if apiKey != assistant.apiKey { assistant.apiKey = apiKey } }
                    Link("Create a key at ollama.com/settings/keys", destination: URL(string: "https://ollama.com/settings/keys")!)
                        .font(.caption)
                }
                HStack {
                    if assistant.models.isEmpty {
                        TextField("Model", text: binding(\.model))
                    } else {
                        Picker("Model", selection: binding(\.model)) {
                            if !assistant.models.contains(s.model) { Text(s.model).tag(s.model) }
                            ForEach(assistant.models, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Button(testing ? "Testing…" : "Test & List Models") { test() }
                        .disabled(testing || (assistant.isCloud && apiKey.isEmpty))
                }
                if let status {
                    Label(status.text, systemImage: status.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(status.ok ? .green : .orange)
                        .font(.caption)
                }
            }

            Section {
                Toggle(isOn: binding(\.rewriteQueries)) {
                    Text("Understand plain-language requests")
                    Text("“the latest ubuntu lts for raspberry pi” becomes a keyword search in the right category. You can always search your exact words instead.")
                }
                Toggle(isOn: binding(\.rerankResults)) {
                    Text("Re-rank results and flag likely fakes")
                    Text("The top 40 results are scored for how well they match what you asked; suspicious ones (an .exe posing as a film, an implausible size) are marked and moved down.")
                }
            } header: {
                Text("What Ollama does")
            } footer: {
                Text(assistant.isCloud
                     ? "With Ollama Cloud, your search text and result names are sent to ollama.com, through Tor or the VPN proxy when those are on. The API key is stored in your keychain."
                     : "With a local Ollama, everything stays on your network.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!s.enabled)
        }
        .formStyle(.grouped)
        .onAppear {
            apiKey = assistant.apiKey
            if endpointKind(s.endpoint) == .custom { customEndpoint = s.endpoint }
        }
    }

    private func endpointKind(_ e: String) -> Endpoint {
        e == SearchAssistant.cloudEndpoint ? .cloud : (e == SearchAssistant.localEndpoint ? .local : .custom)
    }

    private func binding<T: Equatable>(_ kp: WritableKeyPath<SearchAssistant.Settings, T>) -> Binding<T> {
        let assistant = model.searchEngine.assistant
        return Binding(get: { assistant.settings[keyPath: kp] }, set: { v in assistant.update { $0[keyPath: kp] = v } })
    }

    private func test() {
        testing = true
        status = nil
        let assistant = model.searchEngine.assistant
        if endpointKind(assistant.settings.endpoint) == .custom, !customEndpoint.isEmpty {
            assistant.update { $0.endpoint = customEndpoint }
        }
        Task {
            do {
                let models = try await assistant.refreshModels()
                if !models.isEmpty, !models.contains(assistant.settings.model) {
                    assistant.update { $0.model = models.first { $0.hasPrefix("gpt-oss") } ?? models[0] }
                }
                status = ("Connected: \(models.count) model\(models.count == 1 ? "" : "s") available.", true)
            } catch {
                status = (error.localizedDescription, false)
            }
            testing = false
        }
    }
}

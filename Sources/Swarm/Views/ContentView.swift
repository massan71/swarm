import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.phase {
            case .running:
                MainView()
            case .starting:
                ProgressView("Starting the torrent engine…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("The torrent engine couldn’t start", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    SettingsLink { Text("Open Settings…") }
                }
            }
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            if model.sidebar == .search {
                SearchView()
                    .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar() }
            } else {
                torrentDetail
            }
        }
        .searchable(text: $model.search, placement: .toolbar, prompt: model.sidebar == .search ? "Filter results" : "Filter torrents")
        .toolbar { MainToolbar() }
        .sheet(isPresented: $model.showAddSheet) { AddTorrentView(prefill: model.addSheetPrefill) }
        .confirmationDialog(
            removalTitle,
            isPresented: Binding(get: { model.pendingRemoval != nil }, set: { if !$0 { model.pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove") { if let ids = model.pendingRemoval { model.remove(ids, deleteFiles: false) } }
            Button("Remove and Delete Files", role: .destructive) { if let ids = model.pendingRemoval { model.remove(ids, deleteFiles: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removing keeps downloaded data on disk unless you also delete the files.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.lastError ?? "")
        }
    }

    @ViewBuilder private var torrentDetail: some View {
        @Bindable var model = model
            TorrentTableView()
                .overlay {
                    if model.torrents.isEmpty {
                        ContentUnavailableView {
                            Label("No Torrents", systemImage: "arrow.down.doc")
                        } description: {
                            Text("Drop a .torrent file here, open a magnet link, or press ⌘O.")
                        } actions: {
                            Button("Add Torrent…") { model.showAddSheet = true }
                        }
                    }
                }
                .overlay {
                    if dropTargeted {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                            .padding(6)
                            .allowsHitTesting(false)
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    let usable = urls.filter { $0.pathExtension.lowercased() == "torrent" || $0.scheme == "magnet" || $0.scheme?.hasPrefix("http") == true }
                    usable.forEach(model.open)
                    return !usable.isEmpty
                } isTargeted: { dropTargeted = $0 }
                .safeAreaInset(edge: .bottom, spacing: 0) { StatusBar() }
                .inspector(isPresented: $model.showInspector) {
                    InspectorView()
                        .inspectorColumnWidth(min: 280, ideal: 340, max: 520)
                }
    }

    private var removalTitle: String {
        let ids = model.pendingRemoval ?? []
        if ids.count == 1, let t = ids.first.flatMap({ model.torrents[$0] }) { return "Remove “\(t.name)”?" }
        return "Remove \(ids.count) torrents?"
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.addSheetPrefill = ""; model.showAddSheet = true } label: {
                Label("Add", systemImage: "plus")
            }
            .help("Add torrent (⌘O)")

            Button { model.start(model.selection) } label: { Label("Start", systemImage: "play.fill") }
                .disabled(model.selection.isEmpty)
                .help("Start")
            Button { model.stop(model.selection) } label: { Label("Stop", systemImage: "pause.fill") }
                .disabled(model.selection.isEmpty)
                .help("Stop")
            Button { model.pendingRemoval = model.selection } label: { Label("Remove", systemImage: "trash") }
                .disabled(model.selection.isEmpty)
                .help("Remove")

            Toggle(isOn: Binding(get: { model.server.altSpeedEnabled }, set: { _ in model.toggleAltSpeed() })) {
                Label("Alternative Speed Limits", systemImage: "tortoise")
            }
            .help("Alternative speed limits")

            Toggle(isOn: $model.showInspector) { Label("Inspector", systemImage: "sidebar.trailing") }
                .help("Show inspector")
        }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.server
        HStack(spacing: 16) {
            HStack(spacing: 5) {
                Circle().fill(connectionColor).frame(width: 7, height: 7)
                Text(s.connectionStatus.capitalized)
            }
            .help(s.connectionStatus == "firewalled" ? "Incoming connections are blocked; speeds may be lower." : "Network status")
            Text("DHT: \(s.dhtNodes) nodes")
            if let p = model.peerPrivacyStatus {
                Label(p.text, systemImage: p.ok ? "lock.shield.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(p.ok ? .green : .red)
                    .help(p.ok ? "Peer traffic is protected" : "Nothing is sent outside the VPN, so transfers wait until it connects. Check Settings → Privacy.")
            }
            if model.privacy.torForSearch {
                Label(model.tor.statusText, systemImage: "network.badge.shield.half.filled")
                    .foregroundStyle(model.tor.isReady ? .purple : .secondary)
            }
            if s.freeSpace >= 0 { Text("Free: \(Fmt.bytes(s.freeSpace))") }
            Spacer()
            if s.altSpeedEnabled { Image(systemName: "tortoise.fill").foregroundStyle(.orange).help("Alternative speed limits on") }
            Label {
                Text(Fmt.speedAlways(s.dlSpeed) + (s.dlLimit > 0 ? " [\(Fmt.speedAlways(s.dlLimit))]" : ""))
            } icon: { Image(systemName: "arrow.down").foregroundStyle(.blue) }
            .help("Session: \(Fmt.bytes(s.dlSession)) downloaded")
            Label {
                Text(Fmt.speedAlways(s.upSpeed) + (s.upLimit > 0 ? " [\(Fmt.speedAlways(s.upLimit))]" : ""))
            } icon: { Image(systemName: "arrow.up").foregroundStyle(.green) }
            .help("Session: \(Fmt.bytes(s.upSession)) uploaded")
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var connectionColor: Color {
        switch model.server.connectionStatus {
        case "connected": .green
        case "firewalled": .orange
        default: .red
        }
    }
}

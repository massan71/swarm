import AppKit
import SwiftUI

struct SetupView: View {
    enum Problem { case engineMissing, failed(String) }
    @Environment(AppModel.self) private var model
    let problem: Problem

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: icon)
                .font(.system(size: 46))
                .foregroundStyle(.secondary)
            Text(title).font(.title2.bold())

            switch problem {
            case .engineMissing:
                Text("Swarm uses qBittorrent’s engine (qbittorrent-nox) to download. Build it once from the qBittorrent source with the script included in this project:")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                CommandBox(command: "./scripts/build-engine.sh")
                Text("It installs to ~/Library/Application Support/Swarm/bin. Or choose “Remote qBittorrent server” in Settings to control qBittorrent running elsewhere.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            case .failed(let message):
                ScrollView {
                    Text(message)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
            }

            HStack {
                SettingsLink { Text("Open Settings…") }
                Button("Try Again") {
                    Task { await model.connect() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(40)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var icon: String {
        if case .engineMissing = problem { return "shippingbox" }
        return "exclamationmark.triangle"
    }
    private var title: String {
        if case .engineMissing = problem { return "Torrent engine not installed" }
        return model.mode == .local ? "The engine couldn’t start" : "Couldn’t connect"
    }
}

struct CommandBox: View {
    let command: String
    var body: some View {
        HStack {
            Text(command).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .help("Copy")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
    }
}

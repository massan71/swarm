import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Label(Fmt.speedAlways(model.server.dlSpeed), systemImage: "arrow.down").foregroundStyle(.blue)
                Label(Fmt.speedAlways(model.server.upSpeed), systemImage: "arrow.up").foregroundStyle(.green)
                Spacer()
                if model.server.altSpeedEnabled { Image(systemName: "tortoise.fill").foregroundStyle(.orange) }
            }
            .font(.headline)
            .monospacedDigit()

            let active = model.torrents.values
                .filter { $0.isDownloading || $0.isActive }
                .sorted { $0.dlspeed + $0.upspeed > $1.dlspeed + $1.upspeed }
                .prefix(6)

            if active.isEmpty {
                Text(model.phase == .running ? "Nothing transferring" : "Engine not running")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(active)) { t in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.name).lineLimit(1).truncationMode(.middle).font(.callout)
                        ProgressView(value: min(max(t.progress, 0), 1)).controlSize(.small)
                        Text("\(Fmt.percent(t.progress)) · ↓ \(Fmt.speedAlways(t.dlspeed)) · ↑ \(Fmt.speedAlways(t.upspeed))")
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }

            Divider()
            HStack {
                Button("Start All") { model.startAll() }
                Button("Stop All") { model.stopAll() }
                Spacer()
                Button {
                    model.toggleAltSpeed()
                } label: { Image(systemName: "tortoise") }
                    .help("Alternative speed limits")
            }
            HStack {
                Button("Open Swarm") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}

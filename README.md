# Swarm

A native macOS (SwiftUI) torrent client built on **qBittorrent's engine**.

Swarm doesn't fork qBittorrent's Qt interface. It runs qBittorrent's headless daemon,
`qbittorrent-nox` (libtorrent-rasterbar underneath), as a private background engine
and drives it through qBittorrent's Web API v2. The same app can also control a
remote qBittorrent (NAS, seedbox) instead.

## Features

- Sidebar filters (Downloading, Seeding, Completed, Stopped, Active, Errored), categories and tags
- Sortable, customizable torrent table with live progress and speeds (incremental `/sync/maindata`)
- Inspector with General, Files (per-file priority), Trackers and Peers tabs
- Add from magnet/URL/.torrent; drag and drop; opens `.torrent` files and `magnet:` links system-wide
- Start, stop, force start, remove (optionally deleting files), recheck, reannounce, queue order, sequential download, categories
- Global and alternative speed limits, queueing, ratio limit, DHT/PeX/LSD, encryption
- Menu bar extra with speeds and active transfers, Dock badge, completion notifications
- Keeps seeding in the background when the window is closed

## Engine security

For the built-in engine, Swarm:
- uses its own profile at `~/Library/Application Support/Swarm/Engine` (your qBittorrent settings aren't touched)
- binds the Web API to `127.0.0.1` on a random free port
- writes a fresh random password (PBKDF2-SHA512, qBittorrent's own format) on every launch, so other local processes can't drive it
- stops the engine gracefully (SIGTERM → resume data saved) when Swarm quits

## Build

Requirements: macOS 14+, Xcode 16+ / Swift 6 toolchain, Homebrew (for the engine).

```bash
# 1. Build qBittorrent's headless engine from source (one-time; installs brew deps)
./scripts/build-engine.sh

# 2. Build the app bundle -> build/Swarm.app
./scripts/bundle.sh

# Optionally embed the engine inside the .app
EMBED_ENGINE=1 ./scripts/bundle.sh
```

During development: `swift run`.

The engine is looked up in this order: the custom path in Settings, `Swarm.app/Contents/Resources/engine/`,
`~/Library/Application Support/Swarm/bin/`, `/opt/homebrew/bin`, `/usr/local/bin`.

## Layout

```
Sources/Swarm/
  API/QBClient.swift          qBittorrent Web API v2 client (4.x and 5.x)
  Engine/EngineManager.swift  launches/stops qbittorrent-nox, writes its config
  Model/AppModel.swift        app state, sync loop, actions
  Model/Models.swift          Torrent, files, trackers, peers, filters
  Views/                      SwiftUI views (table, inspector, sidebar, settings, menu bar)
scripts/build-engine.sh       builds qbittorrent-nox from upstream source
scripts/bundle.sh             builds and ad-hoc signs Swarm.app
scripts/make-icon.swift       renders Resources/AppIcon.icns
```

## License note

qBittorrent is GPL-2.0-or-later. Swarm talks to it as a separate process over HTTP. If you
distribute Swarm with the engine embedded (`EMBED_ENGINE=1`), you're distributing qBittorrent
too and must follow its GPL terms (provide its source, license text, etc.).

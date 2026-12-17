# Swarm

A native macOS (SwiftUI) torrent client with **qBittorrent's engine built in**.

qBittorrent is a Qt GUI over [libtorrent-rasterbar](https://libtorrent.org). Swarm keeps the
engine and replaces the rest: libtorrent is linked straight into the app through a small
Objective-C++ bridge (`TorrentKit`). There's no separate daemon, no Web API and no Qt. Where
qBittorrent adds logic on top of libtorrent (torrent state model, stop/queue semantics, resume
data handling), TorrentKit follows qBittorrent's behaviour.

## Features

- Sidebar filters (Downloading, Seeding, Completed, Stopped, Active, Errored), categories and tags
- Sortable, customizable torrent table with live progress and speeds
- Inspector with General, Files (per-file priority), Trackers and Peers tabs
- Add from magnet links, `.torrent` files or http(s) links to `.torrent` files; drag and drop;
  opens `.torrent` files and `magnet:` links system-wide
- Start, stop, force start, remove (optionally deleting files), recheck, reannounce, queue order,
  sequential download, categories
- Global and alternative ("tortoise") speed limits, queueing, stop-at-ratio, DHT, LSD, UPnP/NAT-PMP, encryption
- Resume data saved on changes, every 5 minutes and on quit; restored at launch
- Menu bar extra, Dock badge, completion notifications; keeps seeding when the window is closed

## Architecture

```
Sources/TorrentKit/            Objective-C++ bridge over libtorrent (lt::session)
  include/TorrentKit.h         Swift-visible API: TKSession, TKTorrentStatus, TKFile, TKTracker, TKPeer…
  TKSession.mm                 session setup, alert loop, resume data, state mapping
Sources/Swarm/
  Model/AppModel.swift         app state; polls the session off the main thread
  Model/Preferences.swift      engine preferences + categories/tags store
  Model/Models.swift           Swift value types for the UI
  Views/                       SwiftUI views
Sources/torrentkit-smoke/      headless engine test
```

Engine state lives in `~/Library/Application Support/Swarm/Engine` (`session.state` holds DHT
state; `resume/*.fastresume` holds one file per torrent, in libtorrent's format).

## Build

Requirements: macOS 14+, Xcode 16+ (Swift 6 toolchain), Homebrew.

```bash
brew install libtorrent-rasterbar

# Self-contained app -> build/Swarm.app (libtorrent + OpenSSL copied into Contents/Frameworks)
./scripts/bundle.sh

# Development
swift run Swarm

# Engine smoke tests (download + remove, and restart/restore)
swift run torrentkit-smoke <torrent-url-or-magnet> /tmp/dl 30
swift run torrentkit-smoke --persist
```

`Package.swift` reads libtorrent from `/opt/homebrew/opt/libtorrent-rasterbar`; set
`LIBTORRENT_PREFIX` / `BREW_PREFIX` to build against another install. The compile defines must
match the ones libtorrent was built with (`pkg-config --cflags libtorrent-rasterbar`).

## License note

libtorrent is BSD-licensed and OpenSSL is Apache-2.0, so Swarm's choice of license is open. Code
ported from qBittorrent (GPL-2.0-or-later) would make Swarm GPL; so far TorrentKit only mirrors
qBittorrent's behaviour (for example its state mapping) and copies none of its code.

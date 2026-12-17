# Swarm

A native macOS (SwiftUI) torrent client with **qBittorrent's engine built in**.

qBittorrent is a Qt GUI over [libtorrent-rasterbar](https://libtorrent.org). Swarm keeps the
engine and replaces the rest: libtorrent is linked straight into the app through a small
Objective-C++ bridge (`TorrentKit`). There's no separate daemon, no Web API and no Qt. Where
qBittorrent adds logic on top of libtorrent (torrent state model, stop/queue semantics, resume
data handling), TorrentKit follows qBittorrent's behaviour.

## Install

```bash
brew install --cask massan71/tap/swarm
```

Requires macOS 14 (Sonoma) or later on Apple Silicon. Swarm is ad-hoc signed and not notarized;
the cask clears the quarantine flag so it opens normally. To install by hand, download
`Swarm-<version>.zip` from [Releases](https://github.com/massan71/swarm/releases), unzip it into
`/Applications`, then run `xattr -dr com.apple.quarantine /Applications/Swarm.app`.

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

### Search

- One search box over every source at once; results stream in as each source answers
- Duplicates merged by info-hash across sources; ranking combines text match, swarm size,
  popularity and source quality
- Live swarm health: every result's info-hash is looked up on the DHT through the embedded engine
  (for `.torrent`-only results the file is fetched to read its hash), shown as a peer count and health dot
- Sources: Internet Archive (web-seeded, so downloads start even with no peers), Academic Torrents
  and FOSS Torrents (whole catalogues cached locally for a day, searchable offline), plus any number
  of Torznab indexers (Jackett, Prowlarr). Indexer API keys are kept in the keychain
- **Tabs**: each search has its own tab (⌘T); tabs, their results and filters are kept across launches
- **Filters** like qBittorrent's: ranges for size, peers and leechers, plus category (the same nine
  as qBittorrent, mapped to Torznab category codes), hide dead and hide already added
- **qBittorrent search plugins**: import the plugins you use in qBittorrent, or install one from a
  URL or `.py` file; updates come from where each was installed. Swarm ships no plugins. They need
  Python 3.13+ (as in qBittorrent) and run one process per plugin through Swarm's own runner, which
  applies the privacy settings first: through Tor or the VPN proxy, with direct connections and local
  DNS lookups blocked, and nothing at all while the VPN is down. Plugins run with your permissions,
  so install only ones you trust
- **Ollama** (optional): a local Ollama or Ollama Cloud with an API key. It turns plain-language
  requests into keywords and a category (with a one-click "search my exact words"), and re-ranks
  the top 40 results, flagging likely fakes. Cloud requests follow the search route (Tor/VPN proxy);
  the key is kept in the keychain
- Search history, magnet copy, download with or without options

### Privacy

- **Tor for search**: Swarm ships its own Tor client. Searches, catalogue updates and `.torrent`
  downloads go through it with per-destination circuits and a generic User-Agent; nothing is sent
  until Tor is connected. Indexers on localhost or your LAN connect directly. Tor stops with Swarm
- **VPN presets** for peer traffic. NordVPN, PIA, IPVanish, TorGuard and Mullvad use the provider's
  SOCKS5 proxy (torrent traffic only). Proton VPN, ExpressVPN, Surfshark, CyberGhost, Windscribe
  and AirVPN bind to the VPN app's tunnel. Custom proxy (SOCKS5/HTTP) and custom interface are also available
- **Search follows the VPN**: with a SOCKS5/HTTP proxy set and Tor off, search goes through the
  proxy too (switchable), so search sites see the VPN's address
- **Kill switch**: bound to a tunnel (or "Automatic", which follows whichever VPN tunnel is up),
  the engine cannot open any socket while the VPN is down, and search is paused with it
- **Anonymous mode**: no client name or version, no local IP sent to trackers
- BitTorrent itself is deliberately not routed over Tor: it is slow, burdens the network and
  leaks addresses through DHT and peer exchange

## Architecture

```
Sources/TorrentKit/            Objective-C++ bridge over libtorrent (lt::session)
  include/TorrentKit.h         Swift-visible API: TKSession, TKTorrentStatus, TKFile, TKTracker, TKPeer…
  TKSession.mm                 session setup, alert loop, resume data, state mapping
Sources/Swarm/
  Model/AppModel.swift         app state; polls the session off the main thread
  Model/Preferences.swift      engine preferences + categories/tags store
  Model/Models.swift           Swift value types for the UI
  Search/                      providers (Internet Archive, catalogues, Torznab), ranking, DHT checks
  Privacy/                     Tor client manager, proxy/VPN settings and presets, interface discovery
  Views/                       SwiftUI views
Sources/torrentkit-smoke/      headless engine test
```

Engine state lives in `~/Library/Application Support/Swarm/Engine` (`session.state` holds DHT
state; `resume/*.fastresume` holds one file per torrent, in libtorrent's format).

## Build

Requirements: macOS 14+, Xcode 16+ (Swift 6 toolchain), Homebrew.

```bash
brew install libtorrent-rasterbar tor

# Self-contained app -> build/Swarm.app (libtorrent + OpenSSL copied into Contents/Frameworks)
./scripts/bundle.sh

# Development
swift run Swarm

# Engine smoke tests (download + remove, and restart/restore)
swift run torrentkit-smoke <torrent-url-or-magnet> /tmp/dl 30
swift run torrentkit-smoke --persist

# Search self-test: real search over all sources + DHT checks (add --tor, --killswitch)
build/Swarm.app/Contents/MacOS/Swarm --selftest-search "debian" --tor --killswitch
```

### Releasing

```bash
scripts/release.sh 0.2.0 notes.md --dry-run   # build, verify, preview the cask change
scripts/release.sh 0.2.0 notes.md             # tag, publish the GitHub release, update the cask
```

The script builds and verifies the app, publishes `Swarm-<version>.zip` as the `v<version>` release,
then updates `version` and `sha256` in `Casks/swarm.rb` of
[massan71/homebrew-tap](https://github.com/massan71/homebrew-tap) and pushes it. It finds the tap at
`$HOMEBREW_TAP_DIR`, `../homebrew-tap` or where Homebrew keeps it (`brew --repository massan71/tap`).

`Package.swift` reads libtorrent from `/opt/homebrew/opt/libtorrent-rasterbar`; set
`LIBTORRENT_PREFIX` / `BREW_PREFIX` to build against another install. The compile defines must
match the ones libtorrent was built with (`pkg-config --cflags libtorrent-rasterbar`).

## License

Swarm is released under the [MIT License](LICENSE).

The app bundle includes libtorrent-rasterbar (BSD-3-Clause), OpenSSL (Apache-2.0), Tor
(BSD-3-Clause), libevent (BSD-3-Clause) and libscrypt (BSD-2-Clause); their licences are in
`Swarm.app/Contents/Resources/ThirdPartyLicenses`. For plugin compatibility it also bundles
qBittorrent's BSD-licensed search runtime files (`helpers.py`, `novaprinter.py`, `nova2.py`,
`nova2dl.py`) and PySocks, unchanged, in `Resources/nova3`. TorrentKit mirrors qBittorrent's
behaviour (for example its torrent state model) but contains no qBittorrent code.

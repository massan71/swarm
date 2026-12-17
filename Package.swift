// swift-tools-version: 6.0
import Foundation
import PackageDescription

// libtorrent-rasterbar from Homebrew (`brew install libtorrent-rasterbar`).
// Override with LIBTORRENT_PREFIX / BREW_PREFIX if installed elsewhere.
let env = ProcessInfo.processInfo.environment
let brew = env["BREW_PREFIX"] ?? "/opt/homebrew"
let libtorrent = env["LIBTORRENT_PREFIX"] ?? "\(brew)/opt/libtorrent-rasterbar"
let openssl = "\(brew)/opt/openssl@4"   // must match what libtorrent links

// Must match the defines libtorrent was built with (see `pkg-config --cflags libtorrent-rasterbar`).
let libtorrentDefines = [
    "TORRENT_LINKING_SHARED", "BOOST_ASIO_NO_DEPRECATED", "BOOST_SYSTEM_USE_UTF8",
    "TORRENT_USE_OPENSSL", "TORRENT_USE_LIBCRYPTO", "TORRENT_SSL_PEERS",
    "OPENSSL_NO_SSL2", "OPENSSL_NO_SSL3", "OPENSSL_NO_TLS1", "OPENSSL_NO_TLS1_1", "OPENSSL_NO_DTLS1",
]

let package = Package(
    name: "Swarm",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "TorrentKit",
            path: "Sources/TorrentKit",
            publicHeadersPath: "include",
            cxxSettings: libtorrentDefines.map { .define($0) } + [
                .define("TORRENT_ABI_VERSION", to: "2"),
                .unsafeFlags([
                    "-fexceptions", "-fobjc-arc",
                    "-I\(openssl)/include", "-I\(libtorrent)/include", "-I\(brew)/include",
                    "-Wno-deprecated-declarations",
                ]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(libtorrent)/lib", "-ltorrent-rasterbar",
                ]),
            ]
        ),
        .executableTarget(
            name: "torrentkit-smoke",
            dependencies: ["TorrentKit"],
            path: "Sources/torrentkit-smoke"
        ),
        .executableTarget(
            name: "Swarm",
            dependencies: ["TorrentKit"],
            path: "Sources/Swarm",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ],
    cxxLanguageStandard: .cxx17
)

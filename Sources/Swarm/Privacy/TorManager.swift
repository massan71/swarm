import Foundation
import Network

/// Runs Swarm's private Tor client: bundled `tor` binary, own data directory,
/// a random loopback SOCKS port, and `__OwningControllerProcess` so Tor exits with Swarm.
@Observable @MainActor
final class TorManager {
    enum State: Equatable {
        case off
        case starting(Int)       // bootstrap percent
        case ready
        case failed(String)
    }

    private(set) var state: State = .off
    private(set) var socksPort = 0
    private(set) var log: [String] = []
    private(set) var version = ""
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stopping = false

    var isReady: Bool { state == .ready }

    var statusText: String {
        switch state {
        case .off: "Tor off"
        case .starting(let p): "Tor connecting \(p)%"
        case .ready: "Search via Tor"
        case .failed: "Tor failed"
        }
    }

    static func locateBinary() -> String? {
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/MacOS/tor").path
        return [bundled, "/opt/homebrew/bin/tor", "/usr/local/bin/tor"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func start() {
        if let process, process.isRunning { return }
        guard let bin = Self.locateBinary() else {
            state = .failed("Tor isn’t bundled with this build. Install it with “brew install tor” and rebuild.")
            return
        }
        do {
            let port = try Self.freeLoopbackPort()
            let dataDir = AppModel.stateDirectory.appending(path: "Tor", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let torrc = dataDir.appending(path: "torrc")
            if !FileManager.default.fileExists(atPath: torrc.path) {
                FileManager.default.createFile(atPath: torrc.path, contents: Data())
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = [
                "--SocksPort", "127.0.0.1:\(port) IsolateDestAddr",
                "--DataDirectory", dataDir.path,
                "--ClientOnly", "1",
                "--ControlPort", "0",
                "--Log", "notice stdout",
                "--__OwningControllerProcess", String(ProcessInfo.processInfo.processIdentifier),
                "-f", torrc.path,            // empty: ignore any system torrc
                "--defaults-torrc", torrc.path,
            ]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.standardInput = FileHandle.nullDevice
            pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let chunk = String(decoding: h.availableData, as: UTF8.self)
                guard !chunk.isEmpty else { return }
                Task { @MainActor in self?.consume(chunk) }
            }
            p.terminationHandler = { [weak self] proc in
                let code = proc.terminationStatus
                Task { @MainActor in self?.exited(code) }
            }
            stopping = false
            log.removeAll()
            try p.run()
            process = p
            socksPort = port
            state = .starting(0)
            SearchNetwork.setTorPort(nil)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        stopping = true
        SearchNetwork.setTorPort(nil)
        process?.terminate()
        process = nil
        state = .off
    }

    /// Waits for the bootstrap to finish (or fail).
    func waitUntilReady(timeout: TimeInterval = 90) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch state {
            case .ready: return true
            case .failed, .off: return false
            case .starting: try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return isReady
    }

    private func consume(_ chunk: String) {
        for line in chunk.split(separator: "\n").map(String.init) {
            log.append(line)
            if version.isEmpty, let r = line.range(of: "Tor ") , line.contains("running on") {
                version = String(line[r.lowerBound...].prefix(while: { $0 != "(" })).trimmingCharacters(in: .whitespaces)
            }
            if let r = line.range(of: "Bootstrapped ") {
                let pct = Int(line[r.upperBound...].prefix(while: \.isNumber)) ?? 0
                if pct >= 100 {
                    state = .ready
                    SearchNetwork.setTorPort(socksPort)
                } else if state != .ready {
                    state = .starting(pct)
                }
            }
            if line.contains("[err]") { state = .failed(line) }
        }
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    private func exited(_ code: Int32) {
        process = nil
        SearchNetwork.setTorPort(nil)
        if !stopping { state = .failed("Tor exited (code \(code)). \(log.last ?? "")") }
    }

    private static func freeLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        guard ok else { throw POSIXError(.EADDRINUSE) }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}

/// HTTP for search and .torrent downloads. When Tor is required, every request goes through
/// Tor's SOCKS5 port (hostnames resolved by Tor) and nothing falls back to a direct connection.
enum SearchNetwork {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var torPort: Int?
    nonisolated(unsafe) private static var torRequired = false
    nonisolated(unsafe) private static var cached: (port: Int?, session: URLSession)?

    static func setTorPort(_ port: Int?) {
        lock.lock(); defer { lock.unlock() }
        torPort = port
    }

    static func setTorRequired(_ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        torRequired = on
    }

    static var usesTor: Bool {
        lock.lock(); defer { lock.unlock() }
        return torRequired
    }

    static func session() throws -> URLSession {
        lock.lock(); defer { lock.unlock() }
        let port: Int? = torRequired ? torPort : nil
        if torRequired && port == nil {
            throw SearchError.server("Tor isn’t connected yet, so nothing was sent. Search will work once Tor finishes connecting.")
        }
        if let c = cached, c.port == port { return c.session }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = port == nil ? 20 : 60
        config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0"]   // generic UA, no app fingerprint
        if let port {
            let proxy = ProxyConfiguration(socksv5Proxy: NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(integerLiteral: UInt16(port))))
            config.proxyConfigurations = [proxy]
        }
        let s = URLSession(configuration: config)
        cached = (port, s)
        return s
    }

    /// Local and private-network hosts (e.g. Jackett on localhost) can't be reached through Tor,
    /// and stay on the LAN anyway, so they always connect directly.
    static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        if ["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".local") || host.hasSuffix(".lan") { return true }
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
    }

    private static let direct: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    static func data(from url: URL) async throws -> Data {
        let s = isLocal(url) ? direct : try session()
        let (data, resp) = try await s.data(from: url)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw SearchError.http(http.statusCode) }
        return data
    }
}

import Foundation
import CommonCrypto
import Darwin

/// Runs a private, headless qBittorrent engine (qbittorrent-nox) for the app:
/// its own profile directory, a random loopback port, and a fresh random
/// Web UI password on every launch, so nothing else on the machine can drive it.
@Observable @MainActor
final class EngineManager {
    enum Status: Equatable {
        case idle
        case notInstalled
        case starting
        case running(URL)
        case failed(String)
    }

    private(set) var status: Status = .idle
    private(set) var binaryPath: String?
    private(set) var engineVersion = ""
    private(set) var log: [String] = []

    let username = "swarm"
    private var password = ""
    private var process: Process?
    private var stopping = false

    static let customPathKey = "enginePath"

    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "Swarm", directoryHint: .isDirectory)
    }
    static var profileDir: URL { supportDir.appending(path: "Engine", directoryHint: .isDirectory) }
    static var bundledEngineDir: URL { supportDir.appending(path: "bin", directoryHint: .isDirectory) }
    private static var pidFile: URL { supportDir.appending(path: "engine.pid") }
    private static var configFile: URL {
        profileDir.appending(path: "qBittorrent/config/qBittorrent.ini")
    }

    // MARK: - Locating the engine

    static func candidatePaths() -> [String] {
        var paths: [String] = []
        if let custom = UserDefaults.standard.string(forKey: customPathKey), !custom.isEmpty { paths.append(custom) }
        if let res = Bundle.main.resourceURL?.appending(path: "engine/qbittorrent-nox").path { paths.append(res) }
        paths.append(bundledEngineDir.appending(path: "qbittorrent-nox").path)
        paths += ["/opt/homebrew/bin/qbittorrent-nox", "/usr/local/bin/qbittorrent-nox"]
        return paths
    }

    func locateBinary() -> String? {
        Self.candidatePaths().first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: - Lifecycle

    /// Starts the engine and returns a client configuration once its Web API answers.
    func start() async -> QBClient.Config? {
        if case .running = status, let process, process.isRunning { return currentConfig() }
        guard let bin = locateBinary() else {
            status = .notInstalled
            return nil
        }
        binaryPath = bin
        status = .starting
        log.removeAll()
        killStaleEngine()

        do {
            let port = try Self.freeLoopbackPort()
            password = Self.randomPassword()
            try writeConfig(port: port, password: password)

            let help = await Self.runCapture(bin, ["--help"])
            engineVersion = await Self.runCapture(bin, ["--version"]).trimmingCharacters(in: .whitespacesAndNewlines)

            var args = ["--profile=\(Self.profileDir.path)", "--webui-port=\(port)"]
            if help.contains("confirm-legal-notice") { args.append("--confirm-legal-notice") }

            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.standardInput = FileHandle.nullDevice
            pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let chunk = String(decoding: h.availableData, as: UTF8.self)
                guard !chunk.isEmpty else { return }
                Task { @MainActor in self?.appendLog(chunk) }
            }
            p.terminationHandler = { [weak self] proc in
                let reason = proc.terminationReason == .uncaughtSignal ? "signal \(proc.terminationStatus)" : "code \(proc.terminationStatus)"
                Task { @MainActor in self?.engineExited(reason: reason) }
            }
            stopping = false
            try p.run()
            process = p
            try? String(p.processIdentifier).write(to: Self.pidFile, atomically: true, encoding: .utf8)

            let base = URL(string: "http://127.0.0.1:\(port)/")!
            guard await waitForWebAPI(base) else {
                if case .failed = status {} else { status = .failed("The engine did not start listening in time.") }
                p.terminate()
                return nil
            }
            status = .running(base)
            return currentConfig()
        } catch {
            status = .failed(error.localizedDescription)
            return nil
        }
    }

    func currentConfig() -> QBClient.Config? {
        guard case .running(let url) = status else { return nil }
        return .init(baseURL: url, username: username, password: password)
    }

    /// Graceful shutdown; qBittorrent writes resume data on SIGTERM.
    func stop(wait: Bool = false) {
        stopping = true
        guard let p = process, p.isRunning else { return }
        p.terminate()
        if wait {
            let deadline = Date().addingTimeInterval(8)
            while p.isRunning && Date() < deadline { usleep(50_000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            try? FileManager.default.removeItem(at: Self.pidFile)
        }
    }

    private func engineExited(reason: String) {
        process = nil
        try? FileManager.default.removeItem(at: Self.pidFile)
        if stopping {
            status = .idle
        } else {
            let tail = log.suffix(4).joined(separator: "\n")
            status = .failed("The engine exited (\(reason)).\(tail.isEmpty ? "" : "\n\(tail)")")
        }
    }

    private func appendLog(_ chunk: String) {
        log.append(contentsOf: chunk.split(separator: "\n").map(String.init))
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    private func waitForWebAPI(_ base: URL) async -> Bool {
        let url = base.appending(path: "api/v2/app/version")
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if case .failed = status { return false }
            if process?.isRunning != true { return false }
            var req = URLRequest(url: url)
            req.timeoutInterval = 1
            if let (_, resp) = try? await URLSession.shared.data(for: req), resp is HTTPURLResponse { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    /// If a previous session crashed, its engine still holds the profile lock.
    private func killStaleEngine() {
        guard let s = try? String(contentsOf: Self.pidFile, encoding: .utf8),
              let pid = pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0,
           (URL(fileURLWithPath: String(cString: buf)).lastPathComponent.hasPrefix("qbittorrent")) {
            kill(pid, SIGTERM)
            for _ in 0..<80 where kill(pid, 0) == 0 { usleep(100_000) }
        }
        try? FileManager.default.removeItem(at: Self.pidFile)
    }

    // MARK: - Config

    private func writeConfig(port: Int, password: String) throws {
        let url = Self.configFile
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var ini = IniFile(text: (try? String(contentsOf: url, encoding: .utf8)) ?? "")
        ini.set("LegalNotice", "Accepted", "true")
        ini.set("Preferences", "WebUI\\Enabled", "true")
        ini.set("Preferences", "WebUI\\Address", "127.0.0.1")
        ini.set("Preferences", "WebUI\\Port", String(port))
        ini.set("Preferences", "WebUI\\Username", username)
        ini.set("Preferences", "WebUI\\Password_PBKDF2", "\"\(Self.pbkdf2Hash(password))\"")
        ini.set("Preferences", "WebUI\\LocalHostAuth", "true")
        ini.set("Preferences", "WebUI\\CSRFProtection", "true")
        ini.set("Preferences", "WebUI\\HostHeaderValidation", "true")
        ini.set("Preferences", "WebUI\\UseUPnP", "false")
        try ini.text.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// qBittorrent's stored format: @ByteArray(base64(salt):base64(PBKDF2-HMAC-SHA512, 100k iters, 64 bytes))
    static func pbkdf2Hash(_ password: String) -> String {
        var salt = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt)
        var key = [UInt8](repeating: 0, count: 64)
        let pw = Array(password.utf8)
        _ = pw.withUnsafeBufferPointer { pwp in
            pwp.baseAddress!.withMemoryRebound(to: Int8.self, capacity: pw.count) { pwPtr in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pwPtr, pw.count,
                                     salt, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), 100_000,
                                     &key, key.count)
            }
        }
        return "@ByteArray(\(Data(salt).base64EncodedString()):\(Data(key).base64EncodedString()))"
    }

    static func randomPassword() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "A").replacingOccurrences(of: "/", with: "B").replacingOccurrences(of: "=", with: "")
    }

    static func freeLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, len) == 0 && getsockname(fd, sa, &len) == 0
            }
        }
        guard ok else { throw POSIXError(.EADDRINUSE) }
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    nonisolated static func runCapture(_ bin: String, _ args: [String]) async -> String {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: bin)
                p.arguments = args
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                p.standardInput = FileHandle.nullDevice
                do {
                    try p.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    cont.resume(returning: String(decoding: data, as: UTF8.self))
                } catch {
                    cont.resume(returning: "")
                }
            }
        }
    }
}

/// Minimal line-preserving editor for Qt's INI format.
struct IniFile {
    var lines: [String]

    init(text: String) {
        lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        while lines.last == "" { lines.removeLast() }
    }

    var text: String { lines.joined(separator: "\n") + "\n" }

    mutating func set(_ section: String, _ key: String, _ value: String) {
        let header = "[\(section)]"
        let entry = "\(key)=\(value)"
        guard let start = lines.firstIndex(of: header) else {
            if !lines.isEmpty { lines.append("") }
            lines += [header, entry]
            return
        }
        var i = start + 1
        while i < lines.count, !lines[i].hasPrefix("[") {
            if lines[i].hasPrefix(key + "=") { lines[i] = entry; return }
            i += 1
        }
        var insertAt = i
        while insertAt > start + 1, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty { insertAt -= 1 }
        lines.insert(entry, at: insertAt)
    }
}

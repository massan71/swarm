import Foundation

// qBittorrent search plugins (nova3 format): Python files that scrape one site each and print
// `link|name|size|seeds|leech|engine_url|desc_link|pub_date` lines. Swarm runs each plugin in its own
// Python process through `swarm_run.py`, which applies Swarm's Tor/proxy settings before the plugin loads.

enum PluginError: LocalizedError {
    case noPython, invalid(String), failed(String), timedOut
    var errorDescription: String? {
        switch self {
        case .noPython: "Python \(PythonLocator.minimum.map(String.init).joined(separator: ".")) or later is needed for qBittorrent plugins. Install it with `brew install python` or from python.org, or set its path in Settings › Plugins."
        case .invalid(let m): m
        case .failed(let m): m
        case .timedOut: "The plugin didn't answer in time."
        }
    }
}

// MARK: - Python

enum PythonLocator {
    /// qBittorrent's minimum, so plugins written for it work unchanged.
    static let minimum = [3, 13]
    static let overrideKey = "pythonPath"

    struct Found: Equatable, Sendable { let path: String; let version: String }

    static var candidates: [String] {
        var c: [String] = []
        if let o = UserDefaults.standard.string(forKey: overrideKey), !o.isEmpty { c.append(o) }
        c += ["/opt/homebrew/bin/python3", "/usr/local/bin/python3",
              "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
              NSHomeDirectory() + "/.pyenv/shims/python3"]
        // /usr/bin/python3 is a stub that offers to install the developer tools when they're missing.
        if FileManager.default.fileExists(atPath: "/Library/Developer/CommandLineTools/usr/bin/python3")
            || FileManager.default.fileExists(atPath: "/Applications/Xcode.app") {
            c.append("/usr/bin/python3")
        }
        return c
    }

    /// The first Python that is new enough. Slow (runs each candidate), so call off the main thread.
    static func find() -> Found? {
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            if let v = version(of: path), meetsMinimum(v) { return Found(path: path, version: v) }
        }
        return nil
    }

    static func version(of path: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-c", "import sys; print('.'.join(map(str, sys.version_info[:3])))"]
        p.environment = ["PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func meetsMinimum(_ v: String) -> Bool {
        let parts = v.split(separator: ".").compactMap { Int($0) }
        return parts.lexicographicallyPrecedes(minimum) == false
    }
}

// MARK: - Runner

enum PluginRunner {
    static var directory: URL { AppModel.stateDirectory.appending(path: "SearchPlugins", directoryHint: .isDirectory) }
    static var enginesDirectory: URL { directory.appending(path: "engines", directoryHint: .isDirectory) }

    /// The bundled runtime: Contents/Resources/nova3 in the app, Resources/nova3 in a source checkout.
    static var bundledRuntime: URL? {
        if let r = Bundle.main.resourceURL?.appending(path: "nova3"), FileManager.default.fileExists(atPath: r.path) { return r }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            let r = dir.appending(path: "Resources/nova3")
            if FileManager.default.fileExists(atPath: r.appending(path: "swarm_run.py").path) { return r }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    /// Copies the runtime next to the plugins (plugins import `helpers` and `novaprinter` from there).
    static func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: enginesDirectory, withIntermediateDirectories: true)
        let initFile = enginesDirectory.appending(path: "__init__.py")
        if !fm.fileExists(atPath: initFile.path) { fm.createFile(atPath: initFile.path, contents: Data()) }
        guard let src = bundledRuntime else { throw PluginError.failed("The plugin runtime is missing from Swarm.app.") }
        for f in try fm.contentsOfDirectory(atPath: src.path) where f.hasSuffix(".py") {
            let dst = directory.appending(path: f)
            let new = try Data(contentsOf: src.appending(path: f))
            if (try? Data(contentsOf: dst)) != new { try new.write(to: dst, options: .atomic) }
        }
    }

    struct Output: Sendable { var stdout: Data; var stderr: String; var status: Int32; var timedOut: Bool }

    nonisolated(unsafe) private static var cachedPython: PythonLocator.Found??
    private static let lock = NSLock()

    static func python() throws -> PythonLocator.Found {
        lock.lock(); defer { lock.unlock() }
        if case .some(.some(let p)) = cachedPython { return p }
        let p = PythonLocator.find()
        cachedPython = .some(p)
        guard let p else { throw PluginError.noPython }
        return p
    }

    static func resetPython() {
        lock.lock(); defer { lock.unlock() }
        cachedPython = nil
    }

    /// Runs `swarm_run.py <args>` with the current network settings on stdin.
    static func run(_ args: [String], timeout: Duration) async throws -> Output {
        let network = try SearchNetwork.pluginNetworkConfig()
        let python = try await Task.detached { try python() }.value
        try prepare()

        let p = Process()
        p.executableURL = URL(fileURLWithPath: python.path)
        p.arguments = ["-B", directory.appending(path: "swarm_run.py").path] + args
        p.currentDirectoryURL = directory
        p.environment = [
            "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8",
            "PYTHONIOENCODING": "utf-8", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": NSTemporaryDirectory(),
        ]
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var out = Data(), err = Data(), timedOut = false
            func add(_ d: Data, err isErr: Bool) { lock.withLock { if isErr { err.append(d) } else { out.append(d) } } }
            func markTimedOut() { lock.withLock { timedOut = true } }
            func output(_ status: Int32) -> Output {
                lock.withLock { Output(stdout: out, stderr: String(decoding: err, as: UTF8.self), status: status, timedOut: timedOut) }
            }
        }
        let box = Box()
        outPipe.fileHandleForReading.readabilityHandler = { h in box.add(h.availableData, err: false) }
        errPipe.fileHandleForReading.readabilityHandler = { h in box.add(h.availableData, err: true) }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Output, any Error>) in
                p.terminationHandler = { proc in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    box.add(outPipe.fileHandleForReading.readDataToEndOfFile(), err: false)
                    box.add(errPipe.fileHandleForReading.readDataToEndOfFile(), err: true)
                    cont.resume(returning: box.output(proc.terminationStatus))
                }
                do { try p.run() } catch { cont.resume(throwing: error); return }
                inPipe.fileHandleForWriting.write(network + Data("\n".utf8))
                try? inPipe.fileHandleForWriting.close()
                Task.detached {
                    try? await Task.sleep(for: timeout)
                    if p.isRunning { box.markTimedOut(); p.terminate() }
                }
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }

    /// Last meaningful stderr line (usually the exception), for showing to the user.
    static func errorSummary(_ stderr: String) -> String {
        let lines = stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.last ?? "The plugin failed."
    }

    struct Info: Decodable, Sendable { let name: String; let url: String; let categories: [String] }

    static func info(module: String) async throws -> Info {
        let o = try await run(["info", module], timeout: .seconds(20))
        guard o.status == 0, let line = o.stdout.split(separator: UInt8(ascii: "\n")).last,
              let info = try? JSONDecoder().decode(Info.self, from: Data(Array(line))) else {
            throw PluginError.invalid("Not a working qBittorrent search plugin: \(errorSummary(o.stderr))")
        }
        return info
    }

    enum Download: Sendable { case file(Data), magnet(String) }

    /// Fetches a result's .torrent through the plugin (sites often need its cookies or scraping).
    /// Like qBittorrent, accepts either "<file path> <url>" or a magnet link on stdout.
    static func download(module: String, link: String) async throws -> Download {
        let o = try await run(["download", module, link], timeout: .seconds(60))
        if o.timedOut { throw PluginError.timedOut }
        let text = String(decoding: o.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard o.status == 0, let first = text.split(separator: "\n").last?.split(separator: " ").first.map(String.init) else {
            throw PluginError.failed(PluginRunner.errorSummary(o.stderr))
        }
        if first.lowercased().hasPrefix("magnet:") { return .magnet(first) }
        guard first.hasPrefix("/") else { throw PluginError.failed("The plugin returned no torrent.") }
        defer { try? FileManager.default.removeItem(atPath: first) }
        return .file(try Data(contentsOf: URL(fileURLWithPath: first)))
    }

    /// `# VERSION: x.y` from a plugin's source.
    static func version(of source: String) -> String {
        for line in source.split(separator: "\n").prefix(30) where line.hasPrefix("#") && line.uppercased().contains("VERSION:") {
            return line.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "?"
        }
        return "?"
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        return y.lexicographicallyPrecedes(x)
    }
}

// MARK: - Provider

struct PluginProvider: SearchProvider {
    let name: String
    let module: String
    let categories: [String]

    func search(_ query: String, category: SearchCategory) async throws -> [SearchResult] {
        if category != .all, category != .other, !categories.isEmpty, !categories.contains(category.novaName) {
            return []   // the plugin doesn't cover this category
        }
        let words = query.split(separator: " ").map(String.init)
        let o = try await PluginRunner.run(["search", module, category.novaName] + words, timeout: .seconds(60))
        let results = Self.parse(o.stdout, module: module, source: name, category: category)
        if results.isEmpty {
            if o.timedOut { throw PluginError.timedOut }
            if o.status != 0 { throw PluginError.failed(PluginRunner.errorSummary(o.stderr)) }
        }
        return results
    }

    static func parse(_ data: Data, module: String, source: String, category: SearchCategory) -> [SearchResult] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 6, !f[0].isEmpty else { return nil }
            let link = f[0]
            let name = (f[1].removingPercentEncoding ?? f[1]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            let isMagnet = link.lowercased().hasPrefix("magnet:")
            let hash = isMagnet ? Magnet.infoHash(link) : nil
            var r = SearchResult(id: hash ?? "plugin:\(module):\(link)", name: name)
            r.size = Int64(f[2]) ?? -1
            r.seeders = Int(f[3]) ?? -1
            r.leechers = Int(f[4]) ?? -1
            if f.count > 6, !f[6].isEmpty { r.pageURL = URL(string: f[6]) }
            if f.count > 7, let t = Double(f[7]), t > 0 { r.published = Date(timeIntervalSince1970: t) }
            r.infoHash = hash
            if isMagnet { r.magnet = link } else { r.torrentURL = link; r.plugin = module }
            r.sources = [source]
            r.category = category == .all ? .other : category
            return r
        }
    }
}

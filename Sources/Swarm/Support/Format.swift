import Foundation

/// Loose JSON accessors: qBittorrent's API returns numbers, strings and occasionally
/// empty strings for the same field depending on version, so decode defensively.
func jInt64(_ a: Any?) -> Int64 {
    if let n = a as? NSNumber { return n.int64Value }
    if let s = a as? String { return Int64(s) ?? 0 }
    return 0
}
func jInt(_ a: Any?) -> Int { Int(jInt64(a)) }
func jDouble(_ a: Any?) -> Double {
    if let n = a as? NSNumber { return n.doubleValue }
    if let s = a as? String { return Double(s) ?? 0 }
    return 0
}
func jBool(_ a: Any?) -> Bool { (a as? NSNumber)?.boolValue ?? ((a as? String) == "true") }
func jString(_ a: Any?) -> String {
    if let s = a as? String { return s }
    if let n = a as? NSNumber { return n.stringValue }
    return ""
}

enum Fmt {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .binary
        f.allowsNonnumericFormatting = false
        return f
    }()
    static func bytes(_ v: Int64) -> String { v < 0 ? "—" : byteFormatter.string(fromByteCount: v) }
    static func speed(_ v: Int64) -> String { v <= 0 ? "" : bytes(v) + "/s" }
    static func speedAlways(_ v: Int64) -> String { bytes(max(0, v)) + "/s" }

    private static let etaFormatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        f.allowedUnits = [.day, .hour, .minute, .second]
        return f
    }()
    static func eta(_ s: Int64) -> String {
        if s <= 0 || s >= 8_640_000 { return "∞" }
        return etaFormatter.string(from: TimeInterval(s)) ?? "∞"
    }
    static func duration(_ s: Int64) -> String {
        s <= 0 ? "—" : (etaFormatter.string(from: TimeInterval(s)) ?? "—")
    }
    static func ratio(_ r: Double) -> String { r < 0 || r >= 9999 ? "∞" : String(format: "%.2f", r) }
    static func percent(_ p: Double) -> String { String(format: "%.1f%%", p * 100) }
    static func date(_ ts: Int64) -> String {
        guard ts > 0 else { return "—" }
        return Date(timeIntervalSince1970: TimeInterval(ts)).formatted(date: .abbreviated, time: .shortened)
    }
}

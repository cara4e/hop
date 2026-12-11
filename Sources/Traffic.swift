import Darwin
import Foundation

struct ProbeResult: Equatable {
    let time: Date
    let route: String
    let latency: String

    var isDERP: Bool { route.uppercased().hasPrefix("DERP") }

    var displayRoute: String {
        if isDERP { return route }
        if let url = URLComponents(string: "udp://" + route), let host = url.host,
           isIPAddress(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
        {
            return localized("Direct")
        }
        return route
    }

    init?(line: String, at time: Date) {
        guard let via = line.range(of: " via "),
              let duration = line.range(of: " in ", options: .backwards),
              via.upperBound <= duration.lowerBound
        else { return nil }
        self.time = time
        let segment = String(line[via.upperBound..<duration.lowerBound])
        if segment.hasPrefix("DERP("), segment.hasSuffix(")") {
            route = "DERP · " + segment.dropFirst(5).dropLast().uppercased()
        } else {
            route = segment
        }
        let raw = line[duration.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let number = raw.prefix { $0.isNumber || $0 == "." || $0 == "<" }
        let unit = raw.dropFirst(number.count).trimmingCharacters(in: .whitespaces)
        latency = !number.isEmpty && ["ms", "µs", "μs", "us", "ns", "s"].contains(unit)
            ? String(number) + " " + unit : raw
    }
}

struct Rate: Equatable {
    var down = 0.0
    var up = 0.0

    static func + (l: Self, r: Self) -> Self { .init(down: l.down + r.down, up: l.up + r.up) }
    func scaled(_ scale: Double) -> Self { .init(down: down * scale, up: up * scale) }
}

func speed(_ bytes: Double, compact: Bool = false) -> String {
    if compact && bytes < 1000 { return bytes > 0 ? "<1K" : "0K" }
    if !compact && bytes > 0 && bytes < 1 { return "<1 B/s" }
    let units = compact ? ["B", "K", "M", "G", "T"] : ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
    var n = max(0, bytes)
    var i = 0
    while n.rounded() >= 1000 && i < units.count - 1 {
        n /= 1000
        i += 1
    }
    let digits = (i < 2 || n >= (compact ? 99.95 : 100)) ? 0 : (compact || n >= 10 ? 1 : 2)
    return String(format: "%.*f", digits, n) + (compact ? "" : " ") + units[i]
}

struct WindowRate {
    private var intervals: [(start: Double, end: Double, rate: Rate)] = []

    mutating func push(_ rate: Rate, end: Double, seconds: Double) -> Rate {
        intervals.removeAll { $0.end <= end - 3 }
        intervals.append((end - seconds, end, rate))
        var weighted = Rate()
        var duration = 0.0
        for s in intervals {
            let dt = max(0, s.end - max(end - 3, s.start))
            weighted = weighted + s.rate.scaled(dt)
            duration += dt
        }
        return duration > 0 ? weighted.scaled(1 / duration) : Rate()
    }
}

struct Totals: Decodable {
    let download: Int64
    let upload: Int64

    func since(_ old: Self, seconds: Double) -> Rate {
        guard seconds > 0, download >= old.download, upload >= old.upload else { return Rate() }
        return Rate(
            down: Double(download - old.download) / seconds,
            up: Double(upload - old.upload) / seconds
        )
    }
}

struct TrafficMessage: Decodable { let down, up: Double }
struct VersionInfo: Decodable { let version: String }
struct MemoryMessage: Decodable {
    let inuse: Int64
}
struct RulesResponse: Decodable {
    let rules: [RuleStub]?
    struct RuleStub: Decodable {}
}
struct RuleProvidersResponse: Decodable {
    let providers: [String: ProviderStub]?
    struct ProviderStub: Decodable {}
}
struct Snapshot: Decodable {
    let connections: [Connection]?
    var downloadTotal: Int64? = nil
    var uploadTotal: Int64? = nil
}

struct Connection: Decodable, Identifiable {
    let id: String
    let metadata: Metadata
    let chains: [String]?
    let download: Int64
    let upload: Int64
    let rule: String?
    let start: String?

    struct Metadata: Decodable {
        let host: String?
        let destinationIP: String?
        let destinationPort: String?
        let network: String?
        var processPath: String? = nil
        var process: String? = nil

        var processSource: String? {
            [processPath, process].compactMap { $0 }.first { !$0.isEmpty && $0 != "-" }
        }

        var appBundlePath: String? {
            guard let path = processSource, path.hasPrefix("/"), let range = path.range(of: ".app/") else { return nil }
            return String(path[..<range.lowerBound]) + ".app"
        }

        func clientName(mergeBundle: Bool) -> String? {
            if mergeBundle, let path = appBundlePath {
                return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            }
            guard let source = processSource else { return nil }
            if source.hasPrefix("/") { return URL(fileURLWithPath: source).lastPathComponent }
            return source
        }
    }

    var totals: Totals { Totals(download: download, upload: upload) }

    var host: String {
        [metadata.host, metadata.destinationIP].compactMap { $0 }.first { !$0.isEmpty }
            ?? localized("Unknown destination")
    }

    var target: String {
        let address = host.contains(":") ? "[" + host + "]" : host
        return address + (metadata.destinationPort.map { ":" + $0 } ?? "")
    }
}

struct Outbounds: Decodable { let proxies: [String: Outbound] }

struct Outbound: Decodable, Equatable {
    struct Sample: Decodable, Equatable { let delay: Int }
    let type: String
    let now: String?
    let all: [String]?
    let history: [Sample]?

    var delay: Int? { (history?.last?.delay).flatMap { $0 > 0 ? $0 : nil } }
    var latency: String? { delay.map { "\($0) ms" } }

    var isProxyLeaf: Bool {
        let nonProxy = ["", "direct", "block", "reject", "dns", "compatible", "pass", "selector", "urltest", "fallback", "tailscale"]
        return all == nil && !nonProxy.contains(type.lowercased())
    }
}

struct LogFrame: Decodable {
    let type, payload: String
}

struct CoreEvent: Identifiable {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    let id = UUID().uuidString
    let time: Date
    let level: String
    let text: String
    var count: Int = 1

    init?(_ frame: LogFrame, at date: Date = Date()) {
        let severity = frame.type.lowercased()
        guard ["warn", "warning", "error", "fatal", "panic"].contains(severity) else { return nil }
        let stripped = frame.payload.replacingOccurrences(
            of: #"\x1B\[[0-9;]*m"#, with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        time = date
        level = severity
        text = String(stripped.prefix(4096))
    }

    var destination: String? {
        for marker in ["connection to ", "exchange failed for ", "query timeout for "] {
            guard let opening = text.range(of: marker) else { continue }
            let field = text[opening.upperBound...].prefix { !$0.isWhitespace }
            if !field.isEmpty { return String(field) }
        }
        return nil
    }

    var summary: String {
        let cause = text.components(separatedBy: ": ").last ?? text
        switch cause.lowercased() {
        case let s where s.contains("timeout") || s.contains("timed out"): return localized("Timeout")
        case let s where s.contains("connection reset"): return localized("Reset")
        case let s where s.contains("connection refused"): return localized("Refused")
        default: return cause.isEmpty ? severity : cause
        }
    }

    var severity: String { localized(["warn", "warning"].contains(level) ? "Warning" : "Error") }

    var dedupKey: String { "\(level)|\(destination ?? "")|\(summary)" }

    func menuTitle(formatter: DateFormatter? = nil) -> String {
        let timestamp = (formatter ?? Self.timeFormatter).string(from: time)
        let trimmedSummary = summary.count > 60 ? "\(summary.prefix(60))…" : summary
        let detail = destination.map { "\($0) — \(trimmedSummary)" } ?? trimmedSummary
        let repeatSuffix = count > 1 ? " (×\(count))" : ""
        return "[\(timestamp)] [\(severity)] \(detail)\(repeatSuffix)"
    }

    static func record(_ event: CoreEvent, into events: inout [CoreEvent], limit: Int = 100) {
        var merged = event
        if let index = events.firstIndex(where: { $0.dedupKey == event.dedupKey }) {
            merged.count = events[index].count + event.count
            events.remove(at: index)
        }
        events.insert(merged, at: 0)
        if events.count > limit { events.removeLast(events.count - limit) }
    }
}

struct ControllerConfig: Decodable, Equatable {
    let mode: String?
    var modes: [String]? = nil
    var port: Int? = nil
    var mixedPort: Int? = nil
    var socksPort: Int? = nil

    enum CodingKeys: String, CodingKey {
        case mode
        case modes = "mode-list"
        case port
        case mixedPort = "mixed-port"
        case socksPort = "socks-port"
    }

    var displayMode: String? {
        guard let name = mode?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        switch name.lowercased() {
        case "rule": return localized("Rule")
        case "global": return localized("Global")
        case "direct": return localized("Direct")
        default: return name
        }
    }
}

func selectedPath(from group: String, in proxies: [String: Outbound]) -> [String] {
    var path: [String] = []
    var seen: Set<String> = [group]
    var next = proxies[group]?.now
    while let tag = next, !tag.isEmpty, seen.insert(tag).inserted, let node = proxies[tag] {
        path.append(tag)
        if node.all == nil { return path }
        next = node.now
    }
    return []
}

func isIPAddress(_ value: String) -> Bool {
    let address = String(value.prefix { $0 != "%" })
    var v4 = in_addr()
    var v6 = in6_addr()
    return inet_pton(AF_INET, address, &v4) == 1 || inet_pton(AF_INET6, address, &v6) == 1
}

private func timestamp(_ text: String) -> Date? {
    try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")))
}

struct FlowRow: Identifiable {
    var id: String { connection.id }
    var rate: Rate
    var seen: Double
    let started: Date
    let connection: Connection
}

struct Flows {
    private var previous: [String: Totals] = [:]
    private var windows: [String: WindowRate] = [:]
    private var time: Double?
    private(set) var rows: [String: FlowRow] = [:]

    func isActive(_ id: String) -> Bool { previous[id] != nil }

    mutating func ingest(_ inputs: [Connection], at now: Double, keepClosed: Bool = true) {
        let dt = time.map { now - $0 } ?? 0
        var next: [String: Totals] = [:]
        for c in inputs {
            next[c.id] = c.totals
            var r = Rate()
            if let old = previous[c.id], dt > 0, dt < 10 {
                r = windows[c.id, default: WindowRate()].push(
                    c.totals.since(old, seconds: dt), end: now, seconds: dt
                )
            } else {
                windows.removeValue(forKey: c.id)
            }
            let started = rows[c.id]?.started ?? c.start.flatMap(timestamp) ?? Date()
            rows[c.id] = FlowRow(rate: r, seen: now, started: started, connection: c)
        }
        for id in Array(rows.keys) where next[id] == nil {
            windows.removeValue(forKey: id)
            if !keepClosed || now - rows[id]!.seen >= 45 {
                rows.removeValue(forKey: id)
            } else {
                rows[id]?.rate = Rate()
            }
        }
        previous = next
        time = now
    }
}

struct TailStatus: Decodable {
    let BackendState: String
    let Peer: [String: PeerSample]?
    var TailscaleIPs: [String]? = nil
    var local: PeerInfo? = nil

    enum CodingKeys: String, CodingKey {
        case BackendState, Peer, TailscaleIPs
        case local = "Self"
    }
}

struct PeerSample: Decodable {
    let device: PeerInfo
    let counters: Totals

    private enum ByteKeys: String, CodingKey { case RxBytes, TxBytes }

    init(from decoder: Decoder) throws {
        device = try PeerInfo(from: decoder)
        let values = try decoder.container(keyedBy: ByteKeys.self)
        counters = try Totals(
            download: values.decodeIfPresent(Int64.self, forKey: .RxBytes) ?? 0,
            upload: values.decodeIfPresent(Int64.self, forKey: .TxBytes) ?? 0
        )
    }
}

struct PeerInfo: Decodable, Equatable {
    let HostName: String?
    let DNSName: String?
    let TailscaleIPs: [String]?
    let PrimaryRoutes: [String]?
    var Online: Bool? = nil
    var ID: String? = nil
    var PublicKey: String? = nil
    var LastSeen: String? = nil

    var dnsLabel: String? { DNSName?.split(separator: ".").first.map(String.init) }

    var lastSeenDate: Date? {
        guard let LastSeen, !LastSeen.hasPrefix("0001-") else { return nil }
        return timestamp(LastSeen)
    }
}

struct Peers {
    private var previous: [String: Totals] = [:]
    private var time: Double?
    private(set) var items: [String: PeerInfo] = [:]
    private(set) var total: Rate?
    private(set) var localIP: String?
    private(set) var local: PeerInfo?
    private(set) var backend: String?

    func sameDevices(as other: Peers) -> Bool {
        backend == other.backend && local == other.local && localIP == other.localIP && items == other.items
    }

    mutating func ingest(_ status: TailStatus, at now: Double) {
        guard status.BackendState == "Running" else {
            self = Self()
            backend = status.BackendState
            local = status.local
            return
        }
        local = status.local
        backend = status.BackendState
        let ips = Set((status.TailscaleIPs ?? []) + (local?.TailscaleIPs ?? []))
        localIP = status.TailscaleIPs?.first ?? local?.TailscaleIPs?.first
        let samples = (status.Peer ?? [:]).filter { key, sample in
            let peer = sample.device
            if let ownID = local?.ID, !ownID.isEmpty, peer.ID == ownID { return false }
            if let ownKey = local?.PublicKey, ownKey == key || ownKey == peer.PublicKey { return false }
            return ips.isDisjoint(with: peer.TailscaleIPs ?? [])
        }
        let elapsed = time.map { now - $0 } ?? 0
        items = samples.mapValues(\.device)
        let current = samples.mapValues(\.counters)
        total = elapsed > 0 && elapsed < 15 ? current.reduce(Rate()) { sum, entry in
            guard let old = previous[entry.key] else { return sum }
            return sum + entry.value.since(old, seconds: elapsed)
        } : nil
        previous = current
        time = now
    }
}

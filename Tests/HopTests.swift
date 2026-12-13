import Foundation

private var failures = 0
private var checks = 0

private func check(_ condition: Bool, _ message: String = "", file: String = #fileID, line: Int = #line) {
    checks += 1
    if !condition {
        failures += 1
        fputs("FAIL \(file):\(line): \(message)\n", stderr)
    }
}

private func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #fileID, line: Int = #line) {
    checks += 1
    if actual != expected {
        failures += 1
        fputs("FAIL \(file):\(line): \(message) — expected \(expected), got \(actual)\n", stderr)
    }
}

private func testProbeResult() {
    let now = Date(timeIntervalSince1970: 1000)

    let derp = ProbeResult(line: "pong from macbook (100.64.0.2) via DERP(tok) in 23.4ms", at: now)
    check(derp != nil, "DERP line should parse")
    checkEqual(derp?.route, "DERP · TOK")
    checkEqual(derp?.isDERP, true)
    checkEqual(derp?.displayRoute, "DERP · TOK")
    checkEqual(derp?.latency, "23.4 ms")

    let directV4 = ProbeResult(line: "pong from macbook (100.64.0.2) via 192.168.1.5:41641 in 1.2ms", at: now)
    check(directV4 != nil, "Direct IPv4 line should parse")
    checkEqual(directV4?.isDERP, false)
    checkEqual(directV4?.displayRoute, "Direct")
    checkEqual(directV4?.latency, "1.2 ms")

    let directV6 = ProbeResult(line: "pong from macbook via [2001:db8::1]:41641 in 450µs", at: now)
    check(directV6 != nil, "Direct IPv6 line should parse")
    checkEqual(directV6?.displayRoute, "Direct")
    checkEqual(directV6?.latency, "450 µs")

    check(ProbeResult(line: "pong without route", at: now) == nil, "Missing via should fail")
    check(ProbeResult(line: "pong in 5ms via 1.2.3.4:41641", at: now) == nil, "Inverted via/in should fail")
}

private func testCoreEvent() {
    let now = Date(timeIntervalSince1970: 2000)

    check(CoreEvent(LogFrame(type: "info", payload: "started"), at: now) == nil, "info should be ignored")
    check(CoreEvent(LogFrame(type: "warn", payload: "\u{1B}[33m   \u{1B}[0m"), at: now) == nil, "blank payload should be ignored")

    let connEvent = CoreEvent(
        LogFrame(type: "warning", payload: "\u{1B}[33mconnection to example.com:443 failed: i/o timeout\u{1B}[0m"),
        at: now
    )
    check(connEvent != nil, "warning should parse")
    checkEqual(connEvent?.destination, "example.com:443")
    checkEqual(connEvent?.summary, "Timeout")

    let dnsEvent = CoreEvent(
        LogFrame(type: "error", payload: "exchange failed for api.github.com.: connection reset by peer"),
        at: now
    )
    checkEqual(dnsEvent?.destination, "api.github.com.:")
    checkEqual(dnsEvent?.summary, "Reset")

    let refusedEvent = CoreEvent(
        LogFrame(type: "fatal", payload: "query timeout for internal.host: connection refused"),
        at: now
    )
    checkEqual(refusedEvent?.destination, "internal.host:")
    checkEqual(refusedEvent?.summary, "Refused")

    let utc = DateFormatter()
    utc.timeZone = TimeZone(secondsFromGMT: 0)
    utc.dateFormat = "HH:mm:ss"

    checkEqual(connEvent?.menuTitle(formatter: utc), "[00:33:20] [Warning] example.com:443 — Timeout")

    let genericEvent = CoreEvent(
        LogFrame(type: "error", payload: "tls handshake failed"),
        at: now
    )
    checkEqual(genericEvent?.menuTitle(formatter: utc), "[00:33:20] [Error] tls handshake failed")

    var events: [CoreEvent] = []
    if let first = connEvent { CoreEvent.record(first, into: &events) }
    if let other = dnsEvent { CoreEvent.record(other, into: &events) }
    if let dup = CoreEvent(
        LogFrame(type: "warning", payload: "connection to example.com:443 failed: i/o timeout"),
        at: now.addingTimeInterval(65)
    ) {
        CoreEvent.record(dup, into: &events)
    }

    checkEqual(events.count, 2)
    checkEqual(events.first?.count, 2)
    checkEqual(events.first?.menuTitle(formatter: utc), "[00:34:25] [Warning] example.com:443 — Timeout (×2)")
    checkEqual(events.last?.count, 1)
}

private func testSpeedFormatting() {
    checkEqual(speed(0), "0 B/s")
    checkEqual(speed(0.4), "<1 B/s")
    checkEqual(speed(999.4), "999 B/s")
    checkEqual(speed(999.9), "1 KB/s")
    checkEqual(speed(999_999.9), "1.00 MB/s")
    checkEqual(speed(1_500_000), "1.50 MB/s")
    checkEqual(speed(15_500_000), "15.5 MB/s")
    checkEqual(speed(155_500_000), "156 MB/s")

    checkEqual(speed(0, compact: true), "0B")
    checkEqual(speed(512, compact: true), "512B")
    checkEqual(speed(999.4, compact: true), "999B")
    checkEqual(speed(999.9, compact: true), "1K")
    checkEqual(speed(1_500, compact: true), "2K")
    checkEqual(speed(999_999, compact: true), "1.0M")
    checkEqual(speed(1_500_000, compact: true), "1.5M")
}

private func testWindowRate() {
    var window = WindowRate()
    let r1 = window.push(Rate(down: 100, up: 50), end: 1.0, seconds: 1.0)
    checkEqual(r1, Rate(down: 100, up: 50))

    let r2 = window.push(Rate(down: 400, up: 200), end: 2.0, seconds: 1.0)
    checkEqual(r2, Rate(down: 250, up: 125))

    // At end=6.0, intervals ending <= 3.0 are evicted, leaving only the new 1s interval.
    let r3 = window.push(Rate(down: 60, up: 30), end: 6.0, seconds: 1.0)
    checkEqual(r3, Rate(down: 60, up: 30))
}

private func makeConnection(id: String, down: Int64, up: Int64) -> Connection {
    Connection(
        id: id,
        metadata: .init(host: "example.com", destinationIP: nil, destinationPort: "443", network: "tcp"),
        chains: ["DIRECT"],
        download: down,
        upload: up,
        rule: "MATCH",
        start: nil
    )
}

private func testFlowsIngest() {
    var flows = Flows()
    flows.ingest([makeConnection(id: "c1", down: 1000, up: 500)], at: 10.0)
    check(flows.isActive("c1"), "c1 should be active")
    checkEqual(flows.rows["c1"]?.rate, Rate())

    flows.ingest([makeConnection(id: "c1", down: 3000, up: 1500)], at: 12.0)
    checkEqual(flows.rows["c1"]?.rate, Rate(down: 1000, up: 500))

    // dt >= 10 resets window and rate to 0
    flows.ingest([makeConnection(id: "c1", down: 5000, up: 2500)], at: 22.0)
    checkEqual(flows.rows["c1"]?.rate, Rate())

    // Closed retention (< 45s) keeps row with zero rate
    flows.ingest([], at: 30.0, keepClosed: true)
    check(!flows.isActive("c1"), "c1 should no longer be active")
    check(flows.rows["c1"] != nil, "closed row should be retained before 45s")
    checkEqual(flows.rows["c1"]?.rate, Rate())

    // Expiry at >= 45s removes row (22 + 45 = 67)
    flows.ingest([], at: 67.0, keepClosed: true)
    check(flows.rows["c1"] == nil, "closed row should expire at 45s")
}

private func testPeersIngest() throws {
    let json = """
    {
      "BackendState": "Running",
      "TailscaleIPs": ["100.64.0.1"],
      "Self": {
        "ID": "self-id",
        "PublicKey": "key-self",
        "HostName": "my-mac",
        "TailscaleIPs": ["100.64.0.1"]
      },
      "Peer": {
        "key-self": {
          "ID": "self-id",
          "PublicKey": "key-self",
          "HostName": "my-mac",
          "TailscaleIPs": ["100.64.0.1"],
          "RxBytes": 100,
          "TxBytes": 50
        },
        "key-peer": {
          "ID": "peer-id",
          "PublicKey": "key-peer",
          "HostName": "linux-box",
          "TailscaleIPs": ["100.64.0.2"],
          "Online": true,
          "RxBytes": 1000,
          "TxBytes": 500
        }
      }
    }
    """
    let status1 = try JSONDecoder().decode(TailStatus.self, from: Data(json.utf8))
    var peers = Peers()
    peers.ingest(status1, at: 100.0)
    checkEqual(peers.items.count, 1)
    check(peers.items["key-peer"] != nil, "remote peer should be included")
    check(peers.items["key-self"] == nil, "self peer should be filtered out")
    check(peers.total == nil, "first sample has no previous rate")

    let json2 = json
        .replacingOccurrences(of: "\"RxBytes\": 1000", with: "\"RxBytes\": 3000")
        .replacingOccurrences(of: "\"TxBytes\": 500", with: "\"TxBytes\": 1500")
    let status2 = try JSONDecoder().decode(TailStatus.self, from: Data(json2.utf8))
    peers.ingest(status2, at: 102.0)
    checkEqual(peers.total, Rate(down: 1000, up: 500))

    // elapsed >= 15 discards rate
    peers.ingest(status2, at: 120.0)
    check(peers.total == nil, "elapsed >= 15 should yield nil rate")

    // non-Running state resets peers
    let stopped = TailStatus(BackendState: "Stopped", Peer: nil)
    peers.ingest(stopped, at: 125.0)
    checkEqual(peers.backend, "Stopped")
    check(peers.items.isEmpty, "Stopped state should clear items")
    check(peers.total == nil, "Stopped state should clear total rate")
}

private func testSelectedPath() {
    let proxies: [String: Outbound] = [
        "Proxy": Outbound(type: "Selector", now: "Auto", all: ["Auto", "HK"], history: nil),
        "Auto": Outbound(type: "URLTest", now: "HK", all: ["HK", "JP"], history: nil),
        "HK": Outbound(type: "Shadowsocks", now: nil, all: nil, history: [.init(delay: 35)]),
        "CycleA": Outbound(type: "Selector", now: "CycleB", all: ["CycleB"], history: nil),
        "CycleB": Outbound(type: "Selector", now: "CycleA", all: ["CycleA"], history: nil),
        "Broken": Outbound(type: "Selector", now: "MissingNode", all: ["MissingNode"], history: nil),
    ]

    checkEqual(selectedPath(from: "Proxy", in: proxies), ["Auto", "HK"])
    checkEqual(selectedPath(from: "CycleA", in: proxies), [])
    checkEqual(selectedPath(from: "Broken", in: proxies), [])
    checkEqual(selectedPath(from: "UnknownGroup", in: proxies), [])
}

private func testAPIDecoding() throws {
    let configJSON = #"{"mode":"rule","mode-list":["rule","global","direct"],"mixed-port":7890}"#
    let cfg = try JSONDecoder().decode(ControllerConfig.self, from: Data(configJSON.utf8))
    checkEqual(cfg.mode, "rule")
    checkEqual(cfg.mixedPort, 7890)
    checkEqual(cfg.displayMode, "Rule")

    let memJSON = #"{"inuse":12345678}"#
    let mem = try JSONDecoder().decode(MemoryMessage.self, from: Data(memJSON.utf8))
    checkEqual(mem.inuse, 12345678)
}

@main
struct HopTestRunner {
    static func main() throws {
        testProbeResult()
        testCoreEvent()
        testSpeedFormatting()
        testWindowRate()
        testFlowsIngest()
        try testPeersIngest()
        testSelectedPath()
        try testAPIDecoding()

        if failures > 0 {
            fputs("FAILED: \(failures)/\(checks) checks failed\n", stderr)
            exit(1)
        }
        print("OK: \(checks) checks passed")
    }
}

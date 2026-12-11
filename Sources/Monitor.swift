import CFNetwork
import Foundation
import Security
import SystemConfiguration

func primaryInterfaceName() -> String? {
    for family in ["IPv4", "IPv6"] {
        let key = "State:/Network/Global/" + family
        if let state = SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any],
           let name = state[kSCDynamicStorePropNetPrimaryInterface as String] as? String
        {
            return name
        }
    }
    return nil
}

enum AccessKey {
    private static var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.hop.controller",
            kSecAttrAccount as String: "127.0.0.1",
        ]
    }

    static func read() -> String {
        var query = base
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ value: String) -> Bool {
        if value.isEmpty {
            let code = SecItemDelete(base as CFDictionary)
            return code == errSecSuccess || code == errSecItemNotFound
        }
        let attrs = [kSecValueData as String: Data(value.utf8)]
        let result = SecItemUpdate(base as CFDictionary, attrs as CFDictionary)
        if result == errSecItemNotFound {
            return SecItemAdd(base.merging(attrs) { _, b in b } as CFDictionary, nil) == errSecSuccess
        }
        return result == errSecSuccess
    }
}

final class TailCommand: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if let p = process, p.isRunning { p.terminate() }
    }

    static func locate() -> URL? {
        let paths = [
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            NSHomeDirectory() + "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        ]
        let searchPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }.map { String($0) + "/tailscale" }
        return (paths + searchPath)
            .first(where: FileManager.default.isExecutableFile(atPath:))
            .map { URL(fileURLWithPath: $0) }
    }

    func run(_ executable: URL, _ arguments: [String]) async throws -> Data {
        try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async { [self] in
                        let p = Process()
                        let pipe = Pipe()
                        p.executableURL = executable
                        p.arguments = arguments
                        p.standardOutput = pipe
                        p.standardError = FileHandle.nullDevice
                        self.lock.lock()
                        if self.cancelled {
                            self.lock.unlock()
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        do { try p.run() } catch {
                            self.lock.unlock()
                            continuation.resume(throwing: error)
                            return
                        }
                        self.process = p
                        self.lock.unlock()
                        let timeout = DispatchWorkItem { [weak self] in self?.cancel() }
                        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
                        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
                        p.waitUntilExit()
                        timeout.cancel()
                        self.lock.lock()
                        self.process = nil
                        let wasCancelled = self.cancelled
                        self.lock.unlock()
                        if wasCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(returning: bytes)
                        }
                    }
                }
            },
            onCancel: { self.cancel() }
        )
    }
}

struct Failure: LocalizedError {
    var errorDescription: String? { message }
    let message: String
    init(_ message: String) { self.message = message }
}

private final class SocketObserver: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    let opened: @Sendable () -> Void
    init(_ opened: @escaping @Sendable () -> Void) { self.opened = opened }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        opened()
    }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {}
}

@MainActor
final class Monitor: ObservableObject {
    enum Change { case all, traffic, connections, routes, peers, progress }

    var onChange: (Change) -> Void = { _ in }

    var port: Int {
        get {
            let p = UserDefaults.standard.integer(forKey: "port")
            return p == 0 ? 9090 : p
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "port")
        }
    }

    var key: String
    private let locateTailscale: () -> URL?
    private var tailscaleURL: URL?

    var hasTailscale: Bool { tailscaleURL != nil }
    var mergePeers: Bool { hasTailscale && UserDefaults.standard.bool(forKey: "mergePeers") }

    private(set) var total: Rate?
    private(set) var sessionUpload: Int64 = 0
    private(set) var sessionDownload: Int64 = 0
    private(set) var coreVersion: String?
    private(set) var coreMemory: Int64?
    private(set) var coreRulesCount: Int?
    private(set) var coreRuleProvidersCount: Int?
    private(set) var activeConnectionsCount: Int = 0
    private(set) var history: [(TimeInterval, Rate)] = []
    private(set) var flows = Flows()
    private(set) var peers = Peers()
    private(set) var proxies: [String: Outbound] = [:]
    private(set) var config: ControllerConfig?
    private(set) var events: [CoreEvent] = []
    private(set) var logState = localized("Connecting…")

    private var logJob: Task<Void, Never>?
    private var logGeneration = 0
    private var configRevision = 0
    private var proxyRevision = 0

    private enum Operation { case idle, testing, switching }
    private var operation = Operation.idle
    var busy: Bool { operation == .switching }
    var testing: Bool { operation == .testing }

    private(set) var probes: [String: (time: Date, result: ProbeResult?)] = [:]
    private(set) var probingPeer: String?

    var preferredPeer: String? { UserDefaults.standard.string(forKey: "preferredPeer") }
    var peerID: String? {
        if let preferredPeer, peers.items[preferredPeer] != nil { return preferredPeer }
        return sortedPeers.first { peers.items[$0]?.Online != false } ?? sortedPeers.first
    }

    var sortedPeers: [String] {
        peers.items.keys.sorted { a, b in
            let left = peers.items[a]!
            let right = peers.items[b]!
            let lr = !(left.PrimaryRoutes ?? []).isEmpty
            let rr = !(right.PrimaryRoutes ?? []).isEmpty
            return lr == rr ? ((left.HostName ?? ""), a) < ((right.HostName ?? ""), b) : lr
        }
    }

    var outboundGroups: [String] {
        let groups = proxies.keys.filter { $0 != "GLOBAL" && proxies[$0]?.all != nil }.sorted()
        let selected = proxies["GLOBAL"]?.now
        let first = selected.flatMap { groups.contains($0) ? $0 : nil }
            ?? groups.first { proxies[$0]?.type.lowercased() == "selector" && !$0.localizedCaseInsensitiveContains("ipv6") }
        guard let first else { return groups }
        return [first] + groups.filter { $0 != first }
    }

    var selectableGroups: [String] {
        outboundGroups.filter { proxies[$0]?.type.lowercased() == "selector" }
    }

    var primaryOutbounds: [String] {
        let global = proxies["GLOBAL"]
        let selected = global?.now.flatMap { proxies[$0] == nil ? nil : $0 }
        switch config?.mode?.lowercased() {
        case "direct": return []
        case "global": return global?.type.lowercased() == "selector" ? ["GLOBAL"] : [selected ?? outboundGroups.first].compactMap { $0 }
        default: break
        }
        let groups = outboundGroups
        guard let first = groups.first else { return [selected].compactMap { $0 } }
        let rest = groups.dropFirst()
        let secondary = rest.first { $0.caseInsensitiveCompare("IPv6") == .orderedSame }
            ?? rest.first { $0.localizedCaseInsensitiveContains("ipv6") }
            ?? rest.first { proxies[$0]?.type.lowercased() == "selector" }
        return [first, secondary].compactMap { $0 }
    }

    var hideIdle: Bool { UserDefaults.standard.bool(forKey: "hideIdle") }
    var isConnected: Bool { total != nil }

    private(set) var apiStatus = localized("Connecting…")
    private(set) var peerStatus = localized("Awaiting sample")
    private(set) var detailsStatus = localized("Waiting for data")
    private(set) var actionStatus = ""

    private(set) var windowOpen = false
    private(set) var menuOpen = false
    var open: Bool { windowOpen || menuOpen }

    private var trafficJob: Task<Void, Never>?
    private var memoryJob: Task<Void, Never>?
    private var flowJob: Task<Void, Never>?
    private var proxyJob: Task<Void, Never>?
    private var peerJob: Task<Void, Never>?
    private var probeJob: Task<Void, Never>?
    private var actionJob: Task<Void, Never>?

    let session: URLSession

    init(
        key: String? = nil,
        configuration: URLSessionConfiguration = .ephemeral,
        locateTailscale: @escaping () -> URL? = TailCommand.locate
    ) {
        self.locateTailscale = locateTailscale
        self.key = key ?? AccessKey.read()
        let config = configuration
        config.timeoutIntervalForRequest = 8
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        session = URLSession(configuration: config)
        UserDefaults.standard.register(defaults: [
            "autoDetectTailscale": true,
            "keepClosed": true,
            "mergeApps": true,
            "menuStyle": "dual",
        ])
    }

    private func notify(_ change: Change) {
        objectWillChange.send()
        onChange(change)
    }

    private func request(_ parts: [String], ws: Bool = false, query: [URLQueryItem] = []) throws -> URLRequest {
        var url = URLComponents()
        url.scheme = ws ? "ws" : "http"
        url.host = "127.0.0.1"
        url.port = port
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/%?#")
        url.percentEncodedPath = "/" + parts.compactMap { $0.addingPercentEncoding(withAllowedCharacters: allowed) }.joined(separator: "/")
        url.queryItems = query.isEmpty ? nil : query
        guard let address = url.url else { throw Failure(localized("Invalid controller address")) }
        var req = URLRequest(url: address)
        if !key.isEmpty { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return req
    }

    private func http(
        _ parts: [String],
        query: [URLQueryItem] = [],
        method: String = "GET",
        json: [String: String]? = nil
    ) async throws -> Data {
        var req = try request(parts, query: query)
        req.httpMethod = method
        if let json {
            req.httpBody = try JSONEncoder().encode(json)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: req)
        try checkControllerResponse(response)
        return data
    }

    func checkControllerResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 401 {
            throw Failure(key.isEmpty ? localized("API secret required (HTTP 401)") : localized("API secret rejected (HTTP 401)"))
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Failure(localized("Controller returned HTTP %ld", http.statusCode))
        }
    }

    private func lineStream<T: Decodable>(_ path: String, as type: T.Type, consume: (T) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request([path]))
        defer { bytes.task.cancel() }
        try checkControllerResponse(response)
        for try await line in bytes.lines where !line.isEmpty {
            try Task.checkCancellation()
            consume(try JSONDecoder().decode(T.self, from: Data(line.utf8)))
        }
        throw URLError(.networkConnectionLost)
    }

    private func stream(
        _ path: String,
        query: [URLQueryItem] = [],
        observer: SocketObserver? = nil,
        consume: (Data) throws -> Void
    ) async throws {
        let socket = session.webSocketTask(with: try request([path], ws: true, query: query))
        socket.delegate = observer
        socket.maximumMessageSize = 12 * 1024 * 1024
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await withTaskCancellationHandler(
            operation: {
                try Task.checkCancellation()
                socket.resume()
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    try Task.checkCancellation()
                    switch message {
                    case .data(let data): try consume(data)
                    case .string(let string): try consume(Data(string.utf8))
                    @unknown default: break
                    }
                }
            },
            onCancel: { socket.cancel(with: .goingAway, reason: nil) }
        )
    }

    func start() {
        trafficJob?.cancel()
        memoryJob?.cancel()
        logJob?.cancel()
        actionJob?.cancel()
        operation = .idle
        if !windowOpen { stopDetails() }
        events = []
        startLogs()
        total = nil
        sessionUpload = 0
        sessionDownload = 0
        coreVersion = nil
        coreMemory = nil
        coreRulesCount = nil
        coreRuleProvidersCount = nil
        activeConnectionsCount = 0
        config = nil
        history = []
        proxies = [:]
        syncPeerSampling()
        actionStatus = ""
        apiStatus = localized("Connecting…")
        notify(.all)

        trafficJob = Task {
            var backoff: UInt64 = 1
            var reconnecting = false
            while !Task.isCancelled {
                var average = WindowRate()
                var last: TimeInterval?
                do {
                    try await lineStream("traffic", as: TrafficMessage.self) { frame in
                        let t = ProcessInfo.processInfo.systemUptime
                        let dt = last.map { t - $0 } ?? 1
                        guard dt > 0 else { return }
                        if dt > 5 {
                            average = WindowRate()
                            history.removeAll()
                            last = t
                            total = nil
                            notify(.traffic)
                            return
                        }
                        if reconnecting {
                            reconnecting = false
                            startRoutePolling()
                        }
                        last = t
                        backoff = 1
                        let instantRate = Rate(down: frame.down, up: frame.up).scaled(1 / dt)
                        let rate = average.push(
                            instantRate,
                            end: t,
                            seconds: dt
                        )
                        total = rate
                        sessionUpload += Int64(max(0, frame.up))
                        sessionDownload += Int64(max(0, frame.down))
                        history.removeAll { t - $0.0 > 60 }
                        history.append((t, rate))
                        apiStatus = localized("Connected")
                        notify(.traffic)
                    }
                } catch {
                    if Task.isCancelled { return }
                    reconnecting = true
                    total = nil
                    history = []
                    if let failure = error as? Failure {
                        apiStatus = failure.message
                    } else if error is DecodingError {
                        apiStatus = localized("Invalid Clash API traffic response")
                    } else {
                        apiStatus = error.localizedDescription
                    }
                    notify(.traffic)
                }
                try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
                backoff = min(30, backoff * 2)
            }
        }
        if windowOpen { startDetails() } else { startRoutePolling() }
        startMemoryAndVersion()
    }

    private func startMemoryAndVersion() {
        memoryJob?.cancel()
        memoryJob = Task {
            var backoff: UInt64 = 1
            while !Task.isCancelled {
                if coreVersion == nil {
                    if let data = try? await http(["version"]),
                       let info = try? JSONDecoder().decode(VersionInfo.self, from: data)
                    {
                        coreVersion = info.version
                        notify(.traffic)
                    }
                    if let connData = try? await http(["connections"]),
                       let snap = try? JSONDecoder().decode(Snapshot.self, from: connData)
                    {
                        if let up = snap.uploadTotal { sessionUpload = up }
                        if let down = snap.downloadTotal { sessionDownload = down }
                        activeConnectionsCount = snap.connections?.count ?? 0
                        notify(.traffic)
                    }
                    await loadKernelCounts()
                }
                do {
                    try await lineStream("memory", as: MemoryMessage.self) { frame in
                        backoff = 1
                        coreMemory = frame.inuse
                        notify(.traffic)
                    }
                } catch {
                    if Task.isCancelled { return }
                    coreMemory = nil
                    coreVersion = nil
                    coreRulesCount = nil
                    coreRuleProvidersCount = nil
                    notify(.traffic)
                }
                try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
                backoff = min(30, backoff * 2)
            }
        }
    }

    func setWindowOpen(_ value: Bool) {
        guard windowOpen != value else { return }
        windowOpen = value
        if value { startDetails() } else {
            stopDetails()
            startRoutePolling()
        }
        syncPeerSampling()
        notify(.all)
    }

    func setMenuOpen(_ value: Bool) {
        guard menuOpen != value else { return }
        menuOpen = value
        setWindowOpen(value)
    }

    func syncPeerSampling() {
        let executable = UserDefaults.standard.bool(forKey: "autoDetectTailscale") ? locateTailscale() : nil
        let changed = executable != tailscaleURL
        tailscaleURL = executable
        let sample = executable != nil && (open || mergePeers)
        if changed || !sample {
            peerJob?.cancel()
            peerJob = nil
            peers = Peers()
            peerStatus = localized("Awaiting sample")
            if changed { discardMissingProbes() }
        }
        guard sample, let executable, peerJob == nil else { return }
        peerJob = Task {
            while !Task.isCancelled {
                let oldPeers = peers
                let oldStatus = peerStatus
                var seconds: UInt64 = windowOpen ? 3 : 10
                do {
                    let data = try await TailCommand().run(executable, ["status", "--json"])
                    try Task.checkCancellation()
                    let state = try JSONDecoder().decode(TailStatus.self, from: data)
                    peers.ingest(state, at: ProcessInfo.processInfo.systemUptime)
                    if state.BackendState != "Running" {
                        peerStatus = localized("Disconnected")
                        seconds = 15
                    } else if peers.items.isEmpty {
                        peerStatus = localized("No peers")
                    } else {
                        peerStatus = peers.total == nil ? localized("Sampling…") : localized("Peers counted separately")
                    }
                } catch {
                    if Task.isCancelled { return }
                    if !FileManager.default.isExecutableFile(atPath: executable.path) {
                        peerJob = nil
                        syncPeerSampling()
                        notify(.all)
                        return
                    }
                    seconds = 20
                    peers = Peers()
                    peerStatus = localized("Standalone client unavailable")
                }
                discardMissingProbes()
                if windowOpen, probingPeer == nil, let id = peerID { probeIfDue(id) }
                notify(peerStatus == oldStatus && peers.sameDevices(as: oldPeers) ? .traffic : .peers)
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            }
        }
    }

    private func startRoutePolling() {
        proxyJob?.cancel()
        proxyJob = Task {
            while !Task.isCancelled {
                if open || UserDefaults.standard.string(forKey: "menuStyle") == "node" {
                    await loadRouting()
                } else {
                    await loadMode()
                }
                try? await Task.sleep(nanoseconds: windowOpen ? 15_000_000_000 : 60_000_000_000)
            }
        }
    }

    private func loadKernelCounts() async {
        if let rulesData = try? await http(["rules"]),
           let resp = try? JSONDecoder().decode(RulesResponse.self, from: rulesData)
        {
            coreRulesCount = resp.rules?.count
        }
        if let provData = try? await http(["providers", "rules"]),
           let resp = try? JSONDecoder().decode(RuleProvidersResponse.self, from: provData)
        {
            coreRuleProvidersCount = resp.providers?.count
        }
        notify(.routes)
    }

    func receiveConnections(_ snapshot: Snapshot) {
        if let up = snapshot.uploadTotal { sessionUpload = up }
        if let down = snapshot.downloadTotal { sessionDownload = down }
        activeConnectionsCount = snapshot.connections?.count ?? 0
        let keepClosed = UserDefaults.standard.bool(forKey: "keepClosed")
        flows.ingest(snapshot.connections ?? [], at: ProcessInfo.processInfo.systemUptime, keepClosed: keepClosed)
        detailsStatus = ""
        notify(.connections)
        notify(.traffic)
    }

    private func startDetails() {
        stopDetails()
        startRoutePolling()
        flowJob = Task {
            while !Task.isCancelled {
                do {
                    try await stream("connections") { data in
                        receiveConnections(try JSONDecoder().decode(Snapshot.self, from: data))
                    }
                } catch {
                    if Task.isCancelled { return }
                    flows = Flows()
                    detailsStatus = localized("Connection details unavailable")
                    notify(.connections)
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func stopDetails() {
        flowJob?.cancel()
        proxyJob?.cancel()
        if testing {
            actionJob?.cancel()
            operation = .idle
            actionStatus = ""
        }
        cancelProbe()
        flows = Flows()
        detailsStatus = localized("Waiting for data")
    }

    func loadRouting() async {
        async let mode: Void = loadMode()
        do { try await loadProxies() } catch {
            if Task.isCancelled { return }
            proxies = [:]
            notify(.routes)
        }
        await mode
    }

    private func loadMode() async {
        configRevision += 1
        let revision = configRevision
        let config: ControllerConfig?
        do {
            let data = try await http(["configs"])
            config = try JSONDecoder().decode(ControllerConfig.self, from: data)
        } catch {
            config = nil
        }
        guard !Task.isCancelled, revision == configRevision else { return }
        guard self.config != config else { return }
        self.config = config
        notify(.routes)
    }

    private func loadProxies() async throws {
        proxyRevision += 1
        let revision = proxyRevision
        let data = try await http(["proxies"])
        try Task.checkCancellation()
        guard revision == proxyRevision else { return }
        let updated = try JSONDecoder().decode(Outbounds.self, from: data).proxies
        guard proxies != updated else { return }
        proxies = updated
        notify(.routes)
    }

    private func cancelProbe() {
        probeJob?.cancel()
        probeJob = nil
        probingPeer = nil
    }

    private func discardMissingProbes() {
        for id in probes.keys where peers.items[id] == nil { probes.removeValue(forKey: id) }
        if let id = probingPeer, peers.items[id] == nil { cancelProbe() }
    }

    func probe(_ id: String) {
        guard let executable = tailscaleURL,
              open,
              peers.items[id]?.Online != false,
              let ip = peers.items[id]?.TailscaleIPs?.first,
              isIPAddress(ip)
        else { return }
        probeJob?.cancel()
        probingPeer = id
        notify(.peers)
        probeJob = Task {
            let data = try? await TailCommand().run(executable, ["ping", "--c", "3", "--timeout", "2s", ip])
            guard !Task.isCancelled else { return }
            let now = Date()
            let pong = data.flatMap { String(decoding: $0, as: UTF8.self).split(separator: "\n").last { $0.contains("pong from") } }
            probes[id] = (now, pong.flatMap { ProbeResult(line: String($0), at: now) })
            probingPeer = nil
            probeJob = nil
            notify(.peers)
        }
    }

    private func startLogs() {
        logGeneration += 1
        let generation = logGeneration
        logState = localized("Connecting…")
        logJob = Task { [self] in
            var retry: UInt64 = 1
            var refreshPending = false
            while !Task.isCancelled {
                let observer = SocketObserver { [weak self] in
                    Task { @MainActor in
                        guard let self, generation == self.logGeneration else { return }
                        self.logState = ""
                        self.notify(.connections)
                    }
                }
                do {
                    try await stream("logs", query: [.init(name: "level", value: "warn")], observer: observer) { data in
                        if let event = CoreEvent(try JSONDecoder().decode(LogFrame.self, from: data)) {
                            retry = 1
                            CoreEvent.record(event, into: &events)
                            guard windowOpen, !refreshPending else { return }
                            refreshPending = true
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 100_000_000)
                                refreshPending = false
                                if windowOpen && generation == logGeneration { notify(.connections) }
                            }
                        }
                    }
                } catch {
                    if Task.isCancelled { return }
                    logState = localized("Core log stream unavailable")
                    notify(.connections)
                }
                try? await Task.sleep(nanoseconds: retry * 1_000_000_000)
                retry = min(30, retry * 2)
            }
        }
    }

    private func probeIfDue(_ id: String) {
        guard windowOpen,
              probingPeer != id,
              let minutes = Double(UserDefaults.standard.string(forKey: "probeCadence") ?? "5"),
              Date().timeIntervalSince(probes[id]?.time ?? .distantPast) >= minutes * 60
        else { return }
        probe(id)
    }

    func selectPeer(_ id: String) {
        UserDefaults.standard.set(id, forKey: "preferredPeer")
        probeIfDue(id)
        notify(.peers)
    }

    private func perform(_ message: String, test: Bool = false, work: @escaping @MainActor () async throws -> String) {
        guard !busy, !(test && testing) else { return }
        if testing { actionJob?.cancel() }
        operation = test ? .testing : .switching
        actionStatus = message
        notify(.all)
        actionJob = Task {
            do {
                try Task.checkCancellation()
                let result = try await work()
                try Task.checkCancellation()
                actionStatus = result
            } catch {
                if Task.isCancelled { return }
                actionStatus = error.localizedDescription
            }
            operation = .idle
            notify(.all)
        }
    }

    func selectMode(_ name: String) {
        guard config?.modes?.contains(name) == true, config?.mode != name else { return }
        perform(localized("Switching mode…")) { [self] in
            _ = try await http(["configs"], method: "PATCH", json: ["mode": name])
            await loadMode()
            guard config?.mode?.lowercased() == name.lowercased() else {
                throw Failure(localized("Mode change unconfirmed"))
            }
            return ""
        }
    }

    func selectNode(group: String, node: String) {
        guard proxies[group]?.type.lowercased() == "selector",
              proxies[group]?.all?.contains(node) == true
        else { return }
        perform(localized("Switching nodes…")) { [self] in
            _ = try await http(["proxies", group], method: "PUT", json: ["name": node])
            try await loadProxies()
            guard proxies[group]?.now == node else { throw Failure(localized("Node change unconfirmed")) }
            return ""
        }
    }

    func testableNodes(in group: String? = nil) -> [String] {
        let candidates = group.map { proxies[$0]?.all ?? [] } ?? primaryOutbounds
        var seen = Set<String>()
        return candidates.compactMap { candidate in
            let tag = selectedPath(from: candidate, in: proxies).last ?? candidate
            guard let p = proxies[tag],
                  p.all == nil,
                  !["direct", "block", "reject", "dns"].contains(p.type.lowercased()),
                  seen.insert(tag).inserted
            else { return nil }
            return tag
        }
    }

    private func testNodeDelay(_ tag: String) async throws {
        let data = try await http(
            ["proxies", tag, "delay"],
            query: [
                .init(name: "url", value: "https://www.gstatic.com/generate_204"),
                .init(name: "timeout", value: "5000"),
            ]
        )
        _ = try JSONDecoder().decode(Outbound.Sample.self, from: data)
    }

    func testExits(group: String? = nil) {
        let leaves = testableNodes(in: group)
        guard !leaves.isEmpty else { return }
        perform(localized("Testing URL latency…"), test: true) { [self] in
            var failed: [String] = []
            var remaining = leaves.makeIterator()
            await withTaskGroup(of: (String, Bool).self) { tasks in
                func enqueue(_ tag: String) {
                    tasks.addTask { [self] in
                        do {
                            try await self.testNodeDelay(tag)
                            return (tag, true)
                        } catch { return (tag, false) }
                    }
                }
                for _ in 0..<min(4, leaves.count) {
                    if let tag = remaining.next() { enqueue(tag) }
                }
                var completed = 0
                while let (tag, ok) = await tasks.next() {
                    guard !Task.isCancelled else { break }
                    completed += 1
                    actionStatus = localized("Testing URL latency…") + "  " + "\(completed)/\(leaves.count)"
                    notify(.progress)
                    if !ok { failed.append(tag) }
                    if let next = remaining.next() { enqueue(next) }
                }
            }
            try Task.checkCancellation()
            try await loadProxies()
            return failed.isEmpty
                ? ""
                : localized("Test failed: %@", failed.joined(separator: ", "))
        }
    }

    func testPrimaryNode() {
        guard config?.mode?.lowercased() != "direct",
              let group = primaryOutbounds.first,
              let leaf = selectedPath(from: group, in: proxies).last,
              let node = proxies[leaf],
              node.isProxyLeaf
        else { return }
        perform("", test: true) { [self] in
            try await testNodeDelay(leaf)
            try await loadProxies()
            return ""
        }
    }

    func closeAllConnections() {
        perform(localized("Closing connections…")) { [self] in
            _ = try await http(["connections"], method: "DELETE")
            flows = Flows()
            return ""
        }
    }

    func reloadConfig() {
        perform(localized("Reloading config…")) { [self] in
            _ = try await http(["configs"], query: [.init(name: "force", value: "true")], method: "PUT", json: [:])
            await loadRouting()
            await loadKernelCounts()
            return ""
        }
    }
}

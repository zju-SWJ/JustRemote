import Combine
import Foundation
import Network

// MARK: - Discovered Bonjour Mac Model

public struct DiscoveredMac: Identifiable, Equatable, Sendable, Hashable {
    public let id: String
    public let serviceName: String
    public var hostName: String
    public var resolvedHost: String?
    public var port: UInt16?
    public var baseURL: String?
    public var rttMs: Int?
    public var isVerified: Bool
    public var txtMetadata: [String: String]

    public init(
        id: String,
        serviceName: String,
        hostName: String,
        resolvedHost: String? = nil,
        port: UInt16? = nil,
        baseURL: String? = nil,
        rttMs: Int? = nil,
        isVerified: Bool = false,
        txtMetadata: [String: String] = [:]
    ) {
        self.id = id
        self.serviceName = serviceName
        self.hostName = hostName
        self.resolvedHost = resolvedHost
        self.port = port
        self.baseURL = baseURL
        self.rttMs = rttMs
        self.isVerified = isVerified
        self.txtMetadata = txtMetadata
    }
}

// MARK: - Native Apple NWBrowser Bonjour Discovery (`_justremote._tcp`)

@MainActor
public final class BonjourBrowser: ObservableObject {
    @Published public private(set) var discoveredMacs: [DiscoveredMac] = []
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var lastError: String?

    private let browserQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.bonjour", qos: .userInitiated)
    private var browser: NWBrowser?
    private var resolutionTasks: [String: Task<Void, Never>] = [:]
    private let pingSession: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 0.8
        config.timeoutIntervalForResource = 1.2
        config.waitsForConnectivity = false
        self.pingSession = URLSession(configuration: config)
    }

    deinit {
        browser?.cancel()
        pingSession.invalidateAndCancel()
    }

    public func start() {
        guard browser == nil else { return }
        lastError = nil

        let params = NWParameters()
        params.includePeerToPeer = true

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: JustRemoteProtocol.bonjourServiceType,
            domain: nil
        )
        let nwBrowser = NWBrowser(for: descriptor, using: params)

        nwBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.browser === nwBrowser else { return }
                switch state {
                case .ready:
                    self.isScanning = true
                    self.lastError = nil
                case .failed(let error):
                    self.browser?.cancel()
                    self.browser = nil
                    self.isScanning = false
                    self.lastError = error.localizedDescription
                case .cancelled:
                    self.browser = nil
                    self.isScanning = false
                default:
                    break
                }
            }
        }

        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let snapshots = results.compactMap { Self.extractSnapshot(from: $0) }
            Task { @MainActor [weak self] in
                guard let self, self.browser === nwBrowser else { return }
                self.reconcile(snapshots: snapshots)
            }
        }

        self.browser = nwBrowser
        nwBrowser.start(queue: browserQueue)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        isScanning = false
        lastError = nil
        discoveredMacs.removeAll()
        for task in resolutionTasks.values {
            task.cancel()
        }
        resolutionTasks.removeAll()
    }

    public func refresh() {
        stop()
        start()
    }

    // MARK: - Private Resolution & `/api/ping` Verification

    private struct BrowseSnapshot: Sendable {
        let id: String
        let serviceName: String
        let domain: String
        let endpoint: NWEndpoint
        let txt: [String: String]
    }

    private nonisolated static func extractSnapshot(from result: NWBrowser.Result) -> BrowseSnapshot? {
        guard case let .service(name, type, domain, _) = result.endpoint else {
            return nil
        }

        var txtDict: [String: String] = [:]
        if case let .bonjour(record) = result.metadata {
            for (key, value) in record.dictionary {
                txtDict[key] = value
            }
        }

        let id = "\(name).\(type).\(domain)"
        return BrowseSnapshot(
            id: id,
            serviceName: name,
            domain: domain,
            endpoint: result.endpoint,
            txt: txtDict
        )
    }

    private func reconcile(snapshots: [BrowseSnapshot]) {
        let activeIDs = Set(snapshots.map(\.id))

        // Drop disappeared services and cancel their in-flight resolutions.
        discoveredMacs.removeAll { !activeIDs.contains($0.id) }
        for (id, task) in resolutionTasks where !activeIDs.contains(id) {
            task.cancel()
            resolutionTasks.removeValue(forKey: id)
        }

        for snap in snapshots {
            let txtHost = snap.txt["host"]
            let txtPort = snap.txt["port"].flatMap { UInt16($0) }

            if let existingIndex = discoveredMacs.firstIndex(where: { $0.id == snap.id }) {
                discoveredMacs[existingIndex].txtMetadata = snap.txt
                if let txtHost, !txtHost.isEmpty, !discoveredMacs[existingIndex].isVerified {
                    discoveredMacs[existingIndex].hostName = txtHost
                }
            } else {
                let placeholder = DiscoveredMac(
                    id: snap.id,
                    serviceName: snap.serviceName,
                    hostName: (txtHost?.isEmpty == false) ? txtHost! : snap.serviceName,
                    resolvedHost: nil,
                    port: txtPort,
                    baseURL: nil,
                    rttMs: nil,
                    isVerified: false,
                    txtMetadata: snap.txt
                )
                discoveredMacs.append(placeholder)
                resolveAndVerify(snapshot: snap)
            }
        }
    }

    private func resolveAndVerify(snapshot: BrowseSnapshot) {
        resolutionTasks[snapshot.id]?.cancel()

        let session = pingSession
        let queue = browserQueue
        let task = Task { [weak self] in
            guard let resolved = await Self.resolveEndpoint(snapshot.endpoint, queue: queue) else {
                return
            }
            guard !Task.isCancelled else { return }

            let baseURL = Self.formatBaseURL(host: resolved.host, port: resolved.port)
            let ping = await Self.verifyPing(baseURL: baseURL, session: session)
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self,
                      let idx = self.discoveredMacs.firstIndex(where: { $0.id == snapshot.id }) else {
                    return
                }
                self.discoveredMacs[idx].resolvedHost = resolved.host
                self.discoveredMacs[idx].port = resolved.port
                self.discoveredMacs[idx].baseURL = baseURL
                if let ping {
                    self.discoveredMacs[idx].isVerified = true
                    self.discoveredMacs[idx].rttMs = ping.rttMs
                    if let realHost = ping.hostName, !realHost.isEmpty {
                        self.discoveredMacs[idx].hostName = realHost
                    }
                }
            }
        }

        resolutionTasks[snapshot.id] = task
    }

    private struct ResolvedAddress: Sendable {
        let host: String
        let port: UInt16
    }

    private nonisolated static func resolveEndpoint(
        _ endpoint: NWEndpoint,
        queue: DispatchQueue
    ) async -> ResolvedAddress? {
        await withCheckedContinuation { continuation in
            let stateBox = ResolutionStateBox(continuation: continuation)
            let conn = NWConnection(to: endpoint, using: .tcp)

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let remote = conn.currentPath?.remoteEndpoint,
                       case let .hostPort(host, port) = remote {
                        let cleanHost = cleanResolvedHost(host)
                        if let cleanHost {
                            stateBox.finish(ResolvedAddress(host: cleanHost, port: port.rawValue))
                            conn.cancel()
                            return
                        }
                    }
                    stateBox.finish(nil)
                    conn.cancel()
                case .failed, .cancelled:
                    stateBox.finish(nil)
                default:
                    break
                }
            }

            conn.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 2.0) {
                if stateBox.finish(nil) {
                    conn.cancel()
                }
            }
        }
    }

    private nonisolated static func cleanResolvedHost(_ host: NWEndpoint.Host) -> String? {
        switch host {
        case .ipv4(let addr):
            let raw = addr.debugDescription
            // Strip any interface scope suffix like "%en0"
            return raw.split(separator: "%").first.map(String.init)
        case .ipv6(let addr):
            let raw = addr.debugDescription
            return raw.split(separator: "%").first.map(String.init)
        case .name(let name, _):
            return name.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        @unknown default:
            return nil
        }
    }

    private nonisolated static func formatBaseURL(host: String, port: UInt16) -> String {
        if host.contains(":") && !host.hasPrefix("[") {
            return "http://[\(host)]:\(port)"
        }
        return "http://\(host):\(port)"
    }

    private struct PingResult: Sendable {
        let hostName: String?
        let rttMs: Int
    }

    private nonisolated static func verifyPing(baseURL: String, session: URLSession) async -> PingResult? {
        guard let url = URL(string: "\(baseURL)/api/ping") else { return nil }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 0.8

        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            let decoded = try JSONDecoder().decode(PingAPIResponse.self, from: data)
            guard decoded.ok else { return nil }
            let elapsedMs = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded()))
            return PingResult(hostName: decoded.hostName, rttMs: elapsedMs)
        } catch {
            return nil
        }
    }
}

private final class ResolutionStateBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?

    init(continuation: CheckedContinuation<T?, Never>) {
        self.continuation = continuation
    }

    @discardableResult
    func finish(_ value: T?) -> Bool {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        guard let cont else { return false }
        cont.resume(returning: value)
        return true
    }
}

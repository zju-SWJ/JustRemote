import Darwin
import Foundation
import Network

public enum ClientTransport: String, Sendable, Codable, Equatable {
    case lan, tailscale, loopback, unknown

    public var displayLabel: String {
        switch self {
        case .lan: HostLanguage.text("局域网", "LAN")
        case .tailscale: "Tailscale"
        case .loopback: HostLanguage.text("本机", "Local")
        case .unknown: HostLanguage.text("未知", "Unknown")
        }
    }
}

public enum TailscaleRelayState: String, Sendable, Codable, Equatable { case direct, derp, unknown }

public struct TailscaleStatus: Sendable, Equatable {
    public let installed, running: Bool
    public let selfIPv4, magicDNSName, homeDERP: String?
    public let relayState: TailscaleRelayState
    public let peerRelays: [String: TailscalePeerLink]

    public init(installed: Bool = false, running: Bool = false, selfIPv4: String? = nil, magicDNSName: String? = nil,
                homeDERP: String? = nil, relayState: TailscaleRelayState = .unknown, peerRelays: [String: TailscalePeerLink] = [:]) {
        self.installed = installed; self.running = running; self.selfIPv4 = selfIPv4
        self.magicDNSName = magicDNSName; self.homeDERP = homeDERP; self.relayState = relayState; self.peerRelays = peerRelays
    }

    public var summaryLabel: String? {
        guard running else { return nil }
        switch relayState {
        case .direct: return "Direct"
        case .derp: return (homeDERP?.isEmpty == false) ? "DERP (\(homeDERP!))" : "DERP"
        case .unknown: return (homeDERP?.isEmpty == false) ? "DERP (\(homeDERP!))" : nil
        }
    }
}

public struct TailscalePeerLink: Sendable, Equatable {
    public let isDirect: Bool
    public let relay, curAddr: String?
    public let active: Bool
    public init(isDirect: Bool, relay: String?, curAddr: String?, active: Bool) {
        self.isDirect = isDirect; self.relay = relay; self.curAddr = curAddr; self.active = active
    }
}

public struct NetworkInterfaceInfo: Sendable, Equatable {
    public let name, address: String
    public let isRunning: Bool
    public init(name: String, address: String, isRunning: Bool) { self.name = name; self.address = address; self.isRunning = isRunning }
}

public struct NetworkSnapshot: Sendable, Equatable {
    public let hostName: String
    public let bonjourHostName: String?
    public let port: UInt16
    public let lanIP, lanMACAddress: String?
    public let allLANIPs: [String]
    public let tailscaleIP: String?
    public let tailscaleStatus: TailscaleStatus

    public init(hostName: String, bonjourHostName: String? = nil, port: UInt16, lanIP: String?,
                lanMACAddress: String? = nil, allLANIPs: [String] = [], tailscaleIP: String?,
                tailscaleStatus: TailscaleStatus = TailscaleStatus()) {
        self.hostName = hostName; self.bonjourHostName = bonjourHostName; self.port = port; self.lanIP = lanIP
        self.lanMACAddress = lanMACAddress; self.allLANIPs = allLANIPs; self.tailscaleIP = tailscaleIP; self.tailscaleStatus = tailscaleStatus
    }

    public var preferredTailscaleHost: String? { (tailscaleStatus.magicDNSName?.isEmpty == false) ? tailscaleStatus.magicDNSName : (tailscaleIP ?? tailscaleStatus.selfIPv4) }
    public var bonjourURLString: String? { bonjourHostName.flatMap { $0.isEmpty ? nil : "http://\($0):\(port)" } }
    public var lanURLString: String? { lanIP.map { "http://\($0):\(port)" } }
    public var tailscaleURLString: String? { (tailscaleIP ?? tailscaleStatus.selfIPv4).map { "http://\($0):\(port)" } }
    public var tailscaleMagicDNSURLString: String? { tailscaleStatus.magicDNSName.map { "http://\($0):\(port)" } }
}

public enum NetworkDiscovery {
    private static let tailscaleBinaryCandidates = [
        "/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    ]

    public static func discover(port: UInt16, includeTailscaleCLI: Bool = true) async -> NetworkSnapshot {
        let interfaces = enumerateIPv4Interfaces()
        let selected = selectAddresses(from: interfaces)
        let tsStatus = includeTailscaleCLI ? await fetchTailscaleStatus() : TailscaleStatus()
        let resolvedTSIP = (includeTailscaleCLI && tsStatus.installed && !tsStatus.running) ? nil : selected.tailscaleIP
        let lanMAC = selected.lanIP.flatMap { ip in interfaces.first { $0.address == ip }?.name }.flatMap(resolveInterfaceMACAddress)

        return NetworkSnapshot(
            hostName: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            bonjourHostName: resolveBonjourHostName(), port: port,
            lanIP: selected.lanIP, lanMACAddress: lanMAC, allLANIPs: selected.allLANIPs,
            tailscaleIP: resolvedTSIP, tailscaleStatus: tsStatus
        )
    }

    public static func resolveInterfaceMACAddress(interfaceName: String) -> String? {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return nil }
        defer { freeifaddrs(ifaddrPtr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let iface = current.pointee; cursor = iface.ifa_next
            guard let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  String(cString: iface.ifa_name) == interfaceName else { continue }
            let dl = UnsafeRawPointer(addr).assumingMemoryBound(to: sockaddr_dl.self).pointee
            guard Int(dl.sdl_alen) == 6 else { continue }
            let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) ?? 8
            let macPtr = UnsafeRawPointer(addr).assumingMemoryBound(to: UInt8.self).advanced(by: dataOffset + Int(dl.sdl_nlen))
            let bytes = (0..<6).map { macPtr[$0] }
            if !bytes.allSatisfy({ $0 == 0 }) { return bytes.map { String(format: "%02x", $0) }.joined(separator: ":") }
        }
        return nil
    }

    public static func resolveBonjourHostName() -> String? {
        let raw = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.lowercased().hasSuffix(".local") { return raw }
        let short = raw.split(separator: ".").first.map(String.init) ?? raw
        return short.isEmpty ? nil : "\(short).local"
    }

    public static func enumerateIPv4Interfaces() -> [NetworkInterfaceInfo] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(ifaddrPtr) }

        var results: [NetworkInterfaceInfo] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let iface = current.pointee; cursor = iface.ifa_next
            let flags = Int32(iface.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(decoding: hostBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            results.append(NetworkInterfaceInfo(name: String(cString: iface.ifa_name), address: address, isRunning: true))
        }
        return results
    }

    public static func selectAddresses(from interfaces: [NetworkInterfaceInfo]) -> (lanIP: String?, allLANIPs: [String], tailscaleIP: String?) {
        var lan: [(Int, NetworkInterfaceInfo)] = [], ts: [(Int, NetworkInterfaceInfo)] = []
        for info in interfaces where info.isRunning {
            guard let ipv4 = parseIPv4(info.address), !isLoopback(ipv4), !isLinkLocal(ipv4) else { continue }
            if isTailscaleCGNAT(ipv4) { ts.append((info.name.hasPrefix("utun") ? 0 : 1, info)); continue }
            var prio = info.name == "en0" ? 0 : (info.name == "en1" ? 5 : (info.name.hasPrefix("en") ? 10 :
                ((info.name.hasPrefix("bridge") || info.name.hasPrefix("utun") || info.name.hasPrefix("awdl")) ? 80 : 50)))
            if !isRFC1918Private(ipv4) { prio += 20 }
            lan.append((prio, info))
        }
        lan.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.name < $1.1.name }
        ts.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.name < $1.1.name }
        let allLAN = lan.map(\.1.address)
        return (allLAN.first, allLAN, ts.first?.1.address)
    }

    public static func resolveWireTransport(for transport: ClientTransport, hint: String?) -> String {
        switch transport {
        case .tailscale: "tailscale"
        case .lan, .loopback: "lan"
        case .unknown: (hint?.lowercased() == "tailscale") ? "tailscale" : "lan"
        }
    }

    public static func classifyClientAddress(_ rawAddress: String) -> ClientTransport {
        let normalized = normalizeIPAddress(rawAddress)
        let lower = normalized.lowercased()
        if lower == "::1" || lower == "localhost" { return .loopback }
        if lower.hasPrefix("fd7a:115c:a1e0:") { return .tailscale }
        guard let ipv4 = parseIPv4(normalized) else { return .unknown }
        if isLoopback(ipv4) { return .loopback }
        if isTailscaleCGNAT(ipv4) { return .tailscale }
        return (isRFC1918Private(ipv4) || isLinkLocal(ipv4)) ? .lan : .unknown
    }

    public static func extractRemoteIP(from endpoint: NWEndpoint) -> String {
        guard case .hostPort(let host, _) = endpoint else { return "unknown" }
        switch host {
        case .ipv4(let a): return normalizeIPAddress("\(a)")
        case .ipv6(let a): return normalizeIPAddress("\(a)")
        case .name(let n, _): return normalizeIPAddress(n)
        @unknown default: return "unknown"
        }
    }

    public static func normalizeIPAddress(_ raw: String) -> String {
        var ip = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if ip.hasPrefix("[") && ip.hasSuffix("]") { ip = String(ip.dropFirst().dropLast()) }
        if let pct = ip.firstIndex(of: "%") { ip = String(ip[..<pct]) }
        if ip.lowercased().hasPrefix("::ffff:") { ip = String(ip.dropFirst(7)) }
        return ip
    }

    public static func parseIPv4(_ string: String) -> UInt32? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard let byte = UInt8(part) else { return nil }
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    public static func isLoopback(_ ip: UInt32) -> Bool { (ip & 0xFF00_0000) == 0x7F00_0000 }
    public static func isLinkLocal(_ ip: UInt32) -> Bool { (ip & 0xFFFF_0000) == 0xA9FE_0000 }
    public static func isTailscaleCGNAT(_ ip: UInt32) -> Bool { (ip & 0xFFC0_0000) == 0x6440_0000 }
    public static func isRFC1918Private(_ ip: UInt32) -> Bool {
        (ip & 0xFF00_0000) == 0x0A00_0000 || (ip & 0xFFF0_0000) == 0xAC10_0000 || (ip & 0xFFFF_0000) == 0xC0A8_0000
    }

    public static func fetchTailscaleStatus(timeoutSeconds: Double = 2.0) async -> TailscaleStatus {
        guard let binary = tailscaleBinaryCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return TailscaleStatus(installed: false)
        }
        let data: Data? = await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: binary)
            proc.arguments = ["status", "--json"]
            let stdout = Pipe(), stderr = Pipe()
            proc.standardOutput = stdout; proc.standardError = stderr
            do { try proc.run() } catch { return nil }

            let outTask = Task.detached(priority: .utility) { stdout.fileHandleForReading.readDataToEndOfFile() }
            let errTask = Task.detached(priority: .utility) { _ = stderr.fileHandleForReading.readDataToEndOfFile() }
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while proc.isRunning && Date() < deadline { try? await Task.sleep(for: .milliseconds(25)) }
            if proc.isRunning {
                proc.terminate(); try? await Task.sleep(for: .milliseconds(50))
                if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
                _ = await outTask.value; _ = await errTask.value; return nil
            }
            let output = await outTask.value; _ = await errTask.value
            return proc.terminationStatus == 0 ? output : nil
        }.value

        guard let data, !data.isEmpty else { return TailscaleStatus(installed: true, running: false) }
        return parseTailscaleStatusJSON(data)
    }

    public static func parseTailscaleStatusJSON(_ data: Data) -> TailscaleStatus {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["BackendState"] as? String) == "Running" else {
            return TailscaleStatus(installed: true, running: false)
        }
        var selfIPv4: String?, magicDNS: String?, homeDERP: String?
        if let s = root["Self"] as? [String: Any] {
            selfIPv4 = (s["TailscaleIPs"] as? [String])?.first { parseIPv4($0) != nil }
            if let dns = (s["DNSName"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !dns.isEmpty { magicDNS = dns }
            if let relay = s["Relay"] as? String, !relay.isEmpty { homeDERP = relay }
        }

        var peerRelays: [String: TailscalePeerLink] = [:]
        var hasDirect = false, hasDERP = false
        if let peers = root["Peer"] as? [String: Any] {
            for case let peer as [String: Any] in peers.values {
                let curAddr = (peer["CurAddr"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let relay = (peer["Relay"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let active = (peer["Active"] as? Bool) ?? false
                let isDirect = curAddr?.isEmpty == false
                let link = TailscalePeerLink(isDirect: isDirect, relay: relay?.isEmpty == false ? relay : nil,
                                             curAddr: isDirect ? curAddr : nil, active: active)
                if active { if isDirect { hasDirect = true } else if link.relay != nil { hasDERP = true } }
                for ip in (peer["TailscaleIPs"] as? [String] ?? []) where parseIPv4(ip) != nil { peerRelays[ip] = link }
            }
        }
        return TailscaleStatus(
            installed: true, running: true, selfIPv4: selfIPv4, magicDNSName: magicDNS, homeDERP: homeDERP,
            relayState: hasDirect ? .direct : (hasDERP ? .derp : .unknown), peerRelays: peerRelays
        )
    }
}

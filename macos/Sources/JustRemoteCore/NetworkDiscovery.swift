import Darwin
import Foundation
import Network

public enum ClientTransport: String, Sendable, Codable, Equatable {
    case lan
    case tailscale
    case loopback
    case unknown

    public var displayLabel: String {
        switch self {
        case .lan: return HostLanguage.text("局域网", "LAN")
        case .tailscale: return "Tailscale"
        case .loopback: return HostLanguage.text("本机", "Local")
        case .unknown: return HostLanguage.text("未知", "Unknown")
        }
    }
}

public enum TailscaleRelayState: String, Sendable, Codable, Equatable {
    case direct
    case derp
    case unknown
}

public struct TailscaleStatus: Sendable, Equatable {
    public let installed: Bool
    public let running: Bool
    public let selfIPv4: String?
    public let magicDNSName: String?
    public let homeDERP: String?
    public let relayState: TailscaleRelayState
    /// Map of peer Tailscale IPv4 -> relay state ("direct" vs "derp:<region>")
    public let peerRelays: [String: TailscalePeerLink]

    public init(
        installed: Bool = false,
        running: Bool = false,
        selfIPv4: String? = nil,
        magicDNSName: String? = nil,
        homeDERP: String? = nil,
        relayState: TailscaleRelayState = .unknown,
        peerRelays: [String: TailscalePeerLink] = [:]
    ) {
        self.installed = installed
        self.running = running
        self.selfIPv4 = selfIPv4
        self.magicDNSName = magicDNSName
        self.homeDERP = homeDERP
        self.relayState = relayState
        self.peerRelays = peerRelays
    }

    public var summaryLabel: String? {
        guard running else { return nil }
        switch relayState {
        case .direct:
            return "Direct"
        case .derp:
            if let homeDERP, !homeDERP.isEmpty {
                return "DERP (\(homeDERP))"
            }
            return "DERP"
        case .unknown:
            if let homeDERP, !homeDERP.isEmpty {
                return "DERP (\(homeDERP))"
            }
            return nil
        }
    }
}

public struct TailscalePeerLink: Sendable, Equatable {
    public let isDirect: Bool
    public let relay: String?
    public let curAddr: String?
    public let active: Bool

    public init(isDirect: Bool, relay: String?, curAddr: String?, active: Bool) {
        self.isDirect = isDirect
        self.relay = relay
        self.curAddr = curAddr
        self.active = active
    }
}

public struct NetworkInterfaceInfo: Sendable, Equatable {
    public let name: String
    public let address: String
    public let isRunning: Bool

    public init(name: String, address: String, isRunning: Bool) {
        self.name = name
        self.address = address
        self.isRunning = isRunning
    }
}

public struct NetworkSnapshot: Sendable, Equatable {
    public let hostName: String
    public let bonjourHostName: String?
    public let port: UInt16
    public let lanIP: String?
    public let lanMACAddress: String?
    public let allLANIPs: [String]
    public let tailscaleIP: String?
    public let tailscaleStatus: TailscaleStatus

    public init(
        hostName: String,
        bonjourHostName: String? = nil,
        port: UInt16,
        lanIP: String?,
        lanMACAddress: String? = nil,
        allLANIPs: [String] = [],
        tailscaleIP: String?,
        tailscaleStatus: TailscaleStatus = TailscaleStatus()
    ) {
        self.hostName = hostName
        self.bonjourHostName = bonjourHostName
        self.port = port
        self.lanIP = lanIP
        self.lanMACAddress = lanMACAddress
        self.allLANIPs = allLANIPs
        self.tailscaleIP = tailscaleIP
        self.tailscaleStatus = tailscaleStatus
    }

    public var preferredTailscaleHost: String? {
        if let dns = tailscaleStatus.magicDNSName, !dns.isEmpty {
            return dns
        }
        return tailscaleIP ?? tailscaleStatus.selfIPv4
    }

    public var bonjourURLString: String? {
        guard let bonjour = bonjourHostName, !bonjour.isEmpty else { return nil }
        return "http://\(bonjour):\(port)"
    }

    public var lanURLString: String? {
        lanIP.map { "http://\($0):\(port)" }
    }

    public var tailscaleURLString: String? {
        let host = tailscaleIP ?? tailscaleStatus.selfIPv4
        return host.map { "http://\($0):\(port)" }
    }

    public var tailscaleMagicDNSURLString: String? {
        tailscaleStatus.magicDNSName.map { "http://\($0):\(port)" }
    }
}

/// Discovers LAN IPv4 addresses, Tailscale CGNAT addresses, and optional Tailscale CLI status.
public enum NetworkDiscovery {
    private static let tailscaleBinaryCandidates = [
        "/usr/local/bin/tailscale",
        "/opt/homebrew/bin/tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    ]

    public static func discover(port: UInt16, includeTailscaleCLI: Bool = true) async -> NetworkSnapshot {
        let interfaces = enumerateIPv4Interfaces()
        let selected = selectAddresses(from: interfaces)
        let hostName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let bonjourHostName = resolveBonjourHostName()

        var tsStatus = TailscaleStatus()
        if includeTailscaleCLI {
            tsStatus = await fetchTailscaleStatus()
        }

        // Only expose Tailscale IP when Tailscale is actually running AND an active interface holds a CGNAT IP.
        // When `tailscale status --json` reports Stopped / NeedsLogin, never leak a dead 100.x IP into QR pairing!
        let resolvedTSIP: String?
        if includeTailscaleCLI && tsStatus.installed {
            if tsStatus.running {
                resolvedTSIP = selected.tailscaleIP
            } else {
                resolvedTSIP = nil
            }
        } else {
            resolvedTSIP = selected.tailscaleIP
        }

        let primaryLANInterface = selected.lanIP.flatMap { ip in
            interfaces.first(where: { $0.address == ip })?.name
        }
        let lanMAC = primaryLANInterface.flatMap { resolveInterfaceMACAddress(interfaceName: $0) }

        return NetworkSnapshot(
            hostName: hostName,
            bonjourHostName: bonjourHostName,
            port: port,
            lanIP: selected.lanIP,
            lanMACAddress: lanMAC,
            allLANIPs: selected.allLANIPs,
            tailscaleIP: resolvedTSIP,
            tailscaleStatus: tsStatus
        )
    }

    /// Reads the hardware Ethernet/Wi-Fi MAC address (`"aa:bb:cc:dd:ee:ff"`) for `interfaceName` via `getifaddrs` (`AF_LINK`), zero subprocesses!
    public static func resolveInterfaceMACAddress(interfaceName: String) -> String? {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return nil
        }
        defer { freeifaddrs(ifaddrPointer) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let interface = current.pointee
            cursor = interface.ifa_next

            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK) else {
                continue
            }
            let name = String(cString: interface.ifa_name)
            guard name == interfaceName else { continue }

            let dl = UnsafeRawPointer(addr).assumingMemoryBound(to: sockaddr_dl.self).pointee
            let nlen = Int(dl.sdl_nlen)
            let alen = Int(dl.sdl_alen)
            guard alen == 6 else { continue }

            let rawPtr = UnsafeRawPointer(addr).assumingMemoryBound(to: UInt8.self)
            let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) ?? 8
            let macPtr = rawPtr.advanced(by: dataOffset + nlen)
            let bytes = (0..<6).map { macPtr[$0] }
            if bytes.allSatisfy({ $0 == 0 }) { continue }
            return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
        }
        return nil
    }

    /// Resolves this Mac's Bonjour `.local` hostname (e.g. `My-MacBook-Pro.local`).
    public static func resolveBonjourHostName() -> String? {
        let raw = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.lowercased().hasSuffix(".local") {
            return raw
        }
        let short = raw.split(separator: ".").first.map(String.init) ?? raw
        guard !short.isEmpty else { return nil }
        return "\(short).local"
    }

    /// Enumerates all active UP+RUNNING non-loopback IPv4 interfaces via `getifaddrs`.
    public static func enumerateIPv4Interfaces() -> [NetworkInterfaceInfo] {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var results: [NetworkInterfaceInfo] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let interface = current.pointee
            cursor = interface.ifa_next

            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, isRunning, !isLoopback else { continue }

            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let res = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard res == 0 else { continue }

            let address = String(decoding: hostBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let name = String(cString: interface.ifa_name)
            results.append(NetworkInterfaceInfo(name: name, address: address, isRunning: isRunning))
        }
        return results
    }

    /// Pure selection logic (easily unit-testable) for choosing primary LAN IP and Tailscale IP.
    public static func selectAddresses(
        from interfaces: [NetworkInterfaceInfo]
    ) -> (lanIP: String?, allLANIPs: [String], tailscaleIP: String?) {
        var lanCandidates: [(priority: Int, info: NetworkInterfaceInfo)] = []
        var tsCandidates: [(priority: Int, info: NetworkInterfaceInfo)] = []

        for info in interfaces where info.isRunning {
            guard let ipv4 = parseIPv4(info.address) else { continue }
            if isLoopback(ipv4) || isLinkLocal(ipv4) {
                continue
            }
            if isTailscaleCGNAT(ipv4) {
                let prio = info.name.hasPrefix("utun") ? 0 : 1
                tsCandidates.append((prio, info))
                continue
            }

            // Exclude bridge/virtual interfaces unless nothing else is available
            var prio = 50
            if info.name == "en0" {
                prio = 0
            } else if info.name == "en1" {
                prio = 5
            } else if info.name.hasPrefix("en") {
                prio = 10
            } else if info.name.hasPrefix("bridge") || info.name.hasPrefix("utun") || info.name.hasPrefix("awdl") {
                prio = 80
            }
            if !isRFC1918Private(ipv4) {
                prio += 20
            }
            lanCandidates.append((prio, info))
        }

        lanCandidates.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.info.name < rhs.info.name
        }
        tsCandidates.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.info.name < rhs.info.name
        }

        let allLAN = lanCandidates.map(\.info.address)
        return (
            lanIP: allLAN.first,
            allLANIPs: allLAN,
            tailscaleIP: tsCandidates.first?.info.address
        )
    }

    /// Maps a classified `ClientTransport` + optional client hint into the wire transport label (`"lan"` or `"tailscale"`).
    public static func resolveWireTransport(for transport: ClientTransport, hint: String?) -> String {
        switch transport {
        case .tailscale: return "tailscale"
        case .lan, .loopback: return "lan"
        case .unknown: return (hint?.lowercased() == "tailscale") ? "tailscale" : "lan"
        }
    }

    /// Classifies a remote client IP address into LAN, Tailscale (IPv4 CGNAT + IPv6 ULA fd7a:115c:a1e0::/48), Loopback, or Unknown.
    public static func classifyClientAddress(_ rawAddress: String) -> ClientTransport {
        let normalized = normalizeIPAddress(rawAddress)
        let lower = normalized.lowercased()
        if lower == "::1" || lower == "localhost" {
            return .loopback
        }
        // Tailscale IPv6 ULA prefix: fd7a:115c:a1e0::/48
        if lower.hasPrefix("fd7a:115c:a1e0:") {
            return .tailscale
        }
        guard let ipv4 = parseIPv4(normalized) else {
            return .unknown
        }
        if isLoopback(ipv4) {
            return .loopback
        }
        if isTailscaleCGNAT(ipv4) {
            return .tailscale
        }
        if isRFC1918Private(ipv4) || isLinkLocal(ipv4) {
            return .lan
        }
        return .unknown
    }

    /// Extracts and normalizes the remote IP address from a Network.framework `NWEndpoint`
    /// (stripping IPv6 zone IDs and IPv4-mapped `::ffff:` prefixes consistently across WS & QUIC).
    public static func extractRemoteIP(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let addr):
                return normalizeIPAddress("\(addr)")
            case .ipv6(let addr):
                return normalizeIPAddress("\(addr)")
            case .name(let name, _):
                return normalizeIPAddress(name)
            @unknown default:
                return "unknown"
            }
        default:
            return "unknown"
        }
    }

    public static func normalizeIPAddress(_ raw: String) -> String {
        var ip = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if ip.hasPrefix("[") && ip.hasSuffix("]") {
            ip = String(ip.dropFirst().dropLast())
        }
        if let pctIndex = ip.firstIndex(of: "%") {
            ip = String(ip[..<pctIndex])
        }
        if ip.lowercased().hasPrefix("::ffff:") {
            ip = String(ip.dropFirst(7))
        }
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

    public static func isLoopback(_ ip: UInt32) -> Bool {
        (ip & 0xFF00_0000) == 0x7F00_0000 // 127.0.0.0/8
    }

    public static func isLinkLocal(_ ip: UInt32) -> Bool {
        (ip & 0xFFFF_0000) == 0xA9FE_0000 // 169.254.0.0/16
    }

    public static func isTailscaleCGNAT(_ ip: UInt32) -> Bool {
        (ip & 0xFFC0_0000) == 0x6440_0000 // 100.64.0.0/10
    }

    public static func isRFC1918Private(_ ip: UInt32) -> Bool {
        if (ip & 0xFF00_0000) == 0x0A00_0000 { return true } // 10.0.0.0/8
        if (ip & 0xFFF0_0000) == 0xAC10_0000 { return true } // 172.16.0.0/12
        if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return true } // 192.168.0.0/16
        return false
    }

    /// Runs `tailscale status --json` asynchronously with concurrent pipe draining (prevents >64KB pipe deadlock) and a hard timeout.
    public static func fetchTailscaleStatus(timeoutSeconds: Double = 2.0) async -> TailscaleStatus {
        guard let binary = tailscaleBinaryCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return TailscaleStatus(installed: false)
        }

        let data: Data? = await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["status", "--json"]

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            do {
                try process.run()
            } catch {
                return nil
            }

            // Drain stdout & stderr concurrently on detached tasks so >64KB tailnet JSON never blocks the child process.
            let outTask = Task.detached(priority: .utility) {
                stdout.fileHandleForReading.readDataToEndOfFile()
            }
            let errTask = Task.detached(priority: .utility) {
                _ = stderr.fileHandleForReading.readDataToEndOfFile()
            }

            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while process.isRunning && Date() < deadline {
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            if process.isRunning {
                process.terminate()
                try? await Task.sleep(nanoseconds: 50_000_000)
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
                _ = await outTask.value
                _ = await errTask.value
                return nil
            }

            let output = await outTask.value
            _ = await errTask.value
            guard process.terminationStatus == 0 else {
                return nil
            }
            return output
        }.value

        guard let data, !data.isEmpty else {
            return TailscaleStatus(installed: true, running: false)
        }
        return parseTailscaleStatusJSON(data)
    }

    /// Pure JSON parser for `tailscale status --json` output.
    public static func parseTailscaleStatusJSON(_ data: Data) -> TailscaleStatus {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return TailscaleStatus(installed: true, running: false)
        }

        let backendState = root["BackendState"] as? String ?? ""
        let running = backendState == "Running"

        // If Tailscale daemon is stopped / logged out / not running, do NOT expose stale Self.TailscaleIPs or MagicDNS!
        guard running else {
            return TailscaleStatus(
                installed: true,
                running: false,
                selfIPv4: nil,
                magicDNSName: nil,
                homeDERP: nil,
                relayState: .unknown,
                peerRelays: [:]
            )
        }

        var selfIPv4: String?
        var magicDNSName: String?
        var homeDERP: String?

        if let selfNode = root["Self"] as? [String: Any] {
            if let ips = selfNode["TailscaleIPs"] as? [String] {
                selfIPv4 = ips.first(where: { parseIPv4($0) != nil })
            }
            if let dns = selfNode["DNSName"] as? String {
                let trimmed = dns.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if !trimmed.isEmpty {
                    magicDNSName = trimmed
                }
            }
            if let relay = selfNode["Relay"] as? String, !relay.isEmpty {
                homeDERP = relay
            }
        }

        var peerRelays: [String: TailscalePeerLink] = [:]
        var hasActiveDirect = false
        var hasActiveDERP = false

        if let peers = root["Peer"] as? [String: Any] {
            for value in peers.values {
                guard let peer = value as? [String: Any] else { continue }
                let curAddr = (peer["CurAddr"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let relay = (peer["Relay"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let active = (peer["Active"] as? Bool) ?? false
                let isDirect = (curAddr?.isEmpty == false)
                let link = TailscalePeerLink(
                    isDirect: isDirect,
                    relay: (relay?.isEmpty == false) ? relay : nil,
                    curAddr: (curAddr?.isEmpty == false) ? curAddr : nil,
                    active: active
                )
                if active {
                    if isDirect { hasActiveDirect = true }
                    else if link.relay != nil { hasActiveDERP = true }
                }
                if let ips = peer["TailscaleIPs"] as? [String] {
                    for ip in ips where parseIPv4(ip) != nil {
                        peerRelays[ip] = link
                    }
                }
            }
        }

        let relayState: TailscaleRelayState
        if hasActiveDirect {
            relayState = .direct
        } else if hasActiveDERP {
            relayState = .derp
        } else if running {
            relayState = .unknown
        } else {
            relayState = .unknown
        }

        return TailscaleStatus(
            installed: true,
            running: running,
            selfIPv4: selfIPv4,
            magicDNSName: magicDNSName,
            homeDERP: homeDERP,
            relayState: relayState,
            peerRelays: peerRelays
        )
    }
}

import Darwin
import Foundation

// MARK: - Pure-Swift Zero-Config LAN Wake-on-LAN Magic Packet Sender

public enum WakeOnLAN {
    /// Normalizes a MAC address string (e.g. `"AA-BB-CC-DD-EE-FF"` or `"aa:bb:cc:dd:ee:ff"`)
    /// into canonical lowercase colon-separated 6-octet format, or returns `nil` if invalid.
    public static func normalizeMACAddress(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return nil }

        var octets: [String] = []
        octets.reserveCapacity(6)
        for part in parts {
            guard part.count == 2, let byte = UInt8(part, radix: 16) else { return nil }
            octets.append(String(format: "%02x", byte))
        }
        // Reject all-zero or broadcast placeholder MAC addresses.
        let normalized = octets.joined(separator: ":")
        guard normalized != "00:00:00:00:00:00", normalized != "ff:ff:ff:ff:ff:ff" else {
            return nil
        }
        return normalized
    }

    /// Builds a standard 102-byte Wake-on-LAN magic packet (`6 × 0xFF` + `16 × 6-byte MAC`).
    public static func buildMagicPacket(macAddress: String) -> Data? {
        guard let normalized = normalizeMACAddress(macAddress) else { return nil }
        let bytes = normalized.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6 else { return nil }

        var packet = Data(capacity: 102)
        packet.append(contentsOf: [UInt8](repeating: 0xFF, count: 6))
        for _ in 0..<16 {
            packet.append(contentsOf: bytes)
        }
        return packet
    }

    /// Broadcasts a 102-byte WoL magic packet over UDP (`SO_BROADCAST`) to `255.255.255.255:9`.
    @discardableResult
    public static func sendMagicPacket(
        macAddress: String,
        broadcastAddress: String = "255.255.255.255",
        port: UInt16 = 9
    ) -> Bool {
        guard let packet = buildMagicPacket(macAddress: macAddress) else { return false }

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var enableBroadcast: Int32 = 1
        guard Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_BROADCAST,
            &enableBroadcast,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else {
            return false
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard broadcastAddress.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
            return false
        }

        let sent = packet.withUnsafeBytes { raw -> ssize_t in
            guard let base = raw.baseAddress else { return -1 }
            return withUnsafePointer(to: &addr) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.sendto(
                        fd,
                        base,
                        packet.count,
                        0,
                        sockPtr,
                        socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }
        return sent == packet.count
    }
}

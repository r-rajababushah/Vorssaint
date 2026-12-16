// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum USBTetheringDeviceMode: String, Codable, Equatable, Sendable {
    case unknown
    case rndis
    case cdcNCM
    case cdcECM
    case adbOnly
    case mtpOrCharging

    var isNativeEthernet: Bool {
        self == .cdcNCM || self == .cdcECM
    }
}

enum USBTetheringConnectionKind: String, Codable, Equatable, Sendable {
    case none
    case rndisBridge
    case nativeNCM
    case nativeECM
    case adbProxy
}

enum USBTetheringSessionState: String, Codable, Equatable, Sendable {
    case idle
    case starting
    case configuringDHCP
    case connected
    case error
}

struct USBTetheringDeviceInfo: Codable, Equatable, Identifiable, Sendable {
    let locationID: UInt64
    let vendorID: UInt16
    let productID: UInt16
    let mode: USBTetheringDeviceMode
    let hasADB: Bool
    let vendorName: String
    let productName: String
    let serial: String
    let bsdName: String

    var id: UInt64 { locationID }

    var displayName: String {
        let p = productName.trimmingCharacters(in: .whitespacesAndNewlines)
        let v = vendorName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty {
            if !v.isEmpty, !p.localizedCaseInsensitiveContains(v) {
                return "\(v) \(p)"
            }
            return p
        }
        if !v.isEmpty { return v }
        return String(format: "Android USB (%04X:%04X)", vendorID, productID)
    }
}

struct USBTetheringDHCPInfo: Codable, Equatable, Sendable {
    let ipAddress: String?
    let subnetMask: String?
    let router: String?
    let dnsServers: [String]
}

struct USBTetheringStatus: Codable, Equatable, Sendable {
    let sessionState: USBTetheringSessionState
    let connectionKind: USBTetheringConnectionKind
    let activeLocationID: UInt64
    let interfaceName: String
    let macAddress: String
    let dhcp: USBTetheringDHCPInfo?
    let rxBytes: UInt64
    let txBytes: UInt64
    let defaultRouteOverUSB: Bool
    let adbProxyPort: UInt16?
    let adbSystemProxyApplied: Bool
    let errorMessage: String?
}

struct USBTetheringActionResult: Codable, Equatable, Sendable {
    let succeeded: Bool
    let status: USBTetheringStatus?
    let error: String?
}

struct USBTetheringStartRequest: Codable, Equatable, Sendable {
    let locationID: UInt64
    let preferUSBRoute: Bool
}

struct USBTetheringRenewRequest: Codable, Equatable, Sendable {
    let interfaceName: String
    let preferUSBRoute: Bool
}

struct USBTetheringLocalProxyRequest: Codable, Equatable, Sendable {
    let enable: Bool
    let port: UInt16
}

struct AndroidTetherControlPayload: Codable, Equatable, Sendable {
    let action: String
}

enum USBTetheringPolicy {
    static let adbProxyPort: UInt16 = 8767

    static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }

    static func isValidBSDNetworkInterfaceName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 16 else { return false }
        let isAllowedPrefix = trimmed.hasPrefix("en") || trimmed.hasPrefix("feth")
        guard isAllowedPrefix else { return false }
        let suffix = trimmed.hasPrefix("feth") ? trimmed.dropFirst(4) : trimmed.dropFirst(2)
        return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
    }

    static func isValidIPv4Address(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard let value = UInt8(part), String(value) == part else { return false }
        }
        return ip != "0.0.0.0"
    }

    /// Parses the output of `ipconfig getpacket <iface>` into structured IPv4/router/DNS info.
    static func parseIPConfigPacket(_ output: String, fallbackIP: String? = nil) -> USBTetheringDHCPInfo? {
        var yiaddr: String?
        var mask: String?
        var routers: [String] = []
        var dns: [String] = []

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("yiaddr = ") {
                let candidate = String(line.dropFirst("yiaddr = ".count)).trimmingCharacters(in: .whitespaces)
                if isValidIPv4Address(candidate) { yiaddr = candidate }
            } else if line.hasPrefix("subnet_mask (ip_mult):") {
                if let ip = firstBraceItem(in: line), isValidIPv4Address(ip) { mask = ip }
            } else if line.hasPrefix("router (ip_mult):") {
                routers = allBraceItems(in: line).filter(isValidIPv4Address)
            } else if line.hasPrefix("domain_name_server (ip_mult):") {
                dns = allBraceItems(in: line).filter(isValidIPv4Address)
            }
        }

        let effectiveIP = yiaddr ?? (fallbackIP.flatMap { isValidIPv4Address($0) ? $0 : nil })
        if effectiveIP == nil && routers.isEmpty && dns.isEmpty {
            return nil
        }
        return USBTetheringDHCPInfo(
            ipAddress: effectiveIP,
            subnetMask: mask,
            router: routers.first,
            dnsServers: dns
        )
    }

    private static func firstBraceItem(in line: String) -> String? {
        allBraceItems(in: line).first
    }

    private static func allBraceItems(in line: String) -> [String] {
        guard let open = line.firstIndex(of: "{"),
              let close = line[open...].firstIndex(of: "}") else { return [] }
        let inner = line[line.index(after: open)..<close]
        return inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func formatByteCount(_ bytes: UInt64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024.0
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        let gb = mb / 1024.0
        return String(format: "%.2f GB", gb)
    }

    static func formatSpeed(bytesPerSecond: Double) -> String {
        let clamped = max(0, bytesPerSecond)
        if clamped < 1024 {
            return String(format: "%.0f B/s", clamped)
        }
        let kb = clamped / 1024.0
        if kb < 1024 {
            return String(format: "%.1f KB/s", kb)
        }
        let mb = kb / 1024.0
        return String(format: "%.2f MB/s", mb)
    }

    static func formatMAC(_ bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)) -> String {
        String(format: "%02x:%02x:%02x:%02x:%02x:%02x",
               bytes.0, bytes.1, bytes.2, bytes.3, bytes.4, bytes.5)
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation
import SystemConfiguration
import USBTetheringBridge

enum USBTetheringInspector {
    static func scanDevices() -> [USBTetheringDeviceInfo] {
        var raw = Array(
            repeating: vrndis_device_info_t(),
            count: 16
        )
        let count = Int(vrndis_scan_devices(&raw, Int32(raw.count)))
        guard count > 0 else { return [] }

        return raw.prefix(count).map { entry in
            let mode: USBTetheringDeviceMode
            switch entry.mode {
            case Int32(VRNDIS_DEVICE_MODE_RNDIS.rawValue): mode = .rndis
            case Int32(VRNDIS_DEVICE_MODE_CDC_NCM.rawValue): mode = .cdcNCM
            case Int32(VRNDIS_DEVICE_MODE_CDC_ECM.rawValue): mode = .cdcECM
            case Int32(VRNDIS_DEVICE_MODE_ADB_ONLY.rawValue): mode = .adbOnly
            case Int32(VRNDIS_DEVICE_MODE_MTP_OR_CHARGING.rawValue): mode = .mtpOrCharging
            default: mode = .unknown
            }
            return USBTetheringDeviceInfo(
                locationID: entry.location_id,
                vendorID: entry.vendor_id,
                productID: entry.product_id,
                mode: mode,
                hasADB: entry.has_adb,
                vendorName: cString(from: entry.vendor_name),
                productName: cString(from: entry.product_name),
                serial: cString(from: entry.serial),
                bsdName: cString(from: entry.bsd_name)
            )
        }
    }

    static func interfaceTrafficBytes(interfaceName: String) -> (rxBytes: UInt64, txBytes: UInt64, ipAddress: String?, isUp: Bool) {
        guard !interfaceName.isEmpty else { return (0, 0, nil, false) }
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0, nil, false) }
        defer { freeifaddrs(ifaddr) }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var ip: String?
        var isUp = false

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let name = String(cString: current.pointee.ifa_name)
            guard name == interfaceName else { continue }
            let flags = Int32(current.pointee.ifa_flags)
            if (flags & IFF_UP) != 0 { isUp = true }

            guard let addr = current.pointee.ifa_addr else { continue }
            if addr.pointee.sa_family == UInt8(AF_LINK),
               let dataPtr = current.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                rx = UInt64(dataPtr.pointee.ifi_ibytes)
                tx = UInt64(dataPtr.pointee.ifi_obytes)
            } else if addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &host,
                    socklen_t(host.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let candidate = String(cString: host)
                    if USBTetheringPolicy.isValidIPv4Address(candidate), !candidate.hasPrefix("169.254.") {
                        ip = candidate
                    }
                }
            }
        }
        return (rx, tx, ip, isUp)
    }

    static func readDHCPInfo(interfaceName: String) -> USBTetheringDHCPInfo? {
        guard USBTetheringPolicy.isValidBSDNetworkInterfaceName(interfaceName) else { return nil }
        let ifTraffic = interfaceTrafficBytes(interfaceName: interfaceName)
        let packetOutput = runProcess("/usr/sbin/ipconfig", arguments: ["getpacket", interfaceName])
        let parsed = USBTetheringPolicy.parseIPConfigPacket(packetOutput ?? "", fallbackIP: ifTraffic.ipAddress)
        if let parsed { return parsed }
        if let ip = ifTraffic.ipAddress {
            return USBTetheringDHCPInfo(ipAddress: ip, subnetMask: nil, router: nil, dnsServers: [])
        }
        return nil
    }

    static func globalNetworkState() -> (primaryInterface: String?, defaultRouter: String?, dnsServers: [String]) {
        guard let store = SCDynamicStoreCreate(nil, "com.vorssaint.utils.usbtether.inspect" as CFString, nil, nil) else {
            return (nil, nil, [])
        }
        let ipv4Dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let dnsDict = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        let primary = ipv4Dict?["PrimaryInterface"] as? String
        let router = ipv4Dict?["Router"] as? String
        let dns = dnsDict?["ServerAddresses"] as? [String] ?? []
        return (primary, router, dns)
    }

    static func runProcess(_ path: String, arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        do {
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    private static func cString<T>(from tuple: T) -> String {
        withUnsafePointer(to: tuple) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cPtr in
                String(cString: cPtr)
            }
        }
    }
}

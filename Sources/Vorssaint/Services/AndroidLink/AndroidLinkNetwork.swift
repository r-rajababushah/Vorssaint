// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreImage
import Darwin
import Foundation

/// Enumerates local IPv4 addresses and renders QR codes for offline Android pairing.
enum AndroidLinkNetworkInfo {
    struct InterfaceAddress: Identifiable, Hashable {
        let name: String
        let address: String
        let kindLabel: String

        var id: String { "\(name):\(address)" }
    }

    static func localIPv4Addresses() -> [InterfaceAddress] {
        var addresses: [InterfaceAddress] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            guard let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }

            let name = String(cString: current.pointee.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }
            let ip = String(cString: hostname)
            guard !ip.hasPrefix("169.254.") else { continue }

            let kind: String
            if name == "en0" {
                kind = "Wi-Fi"
            } else if name.hasPrefix("bridge") {
                kind = "Hotspot"
            } else {
                kind = name
            }
            addresses.append(InterfaceAddress(name: name, address: ip, kindLabel: kind))
        }

        // Prefer Wi-Fi (en0), then Hotspot (bridge*), then any remaining interface.
        return addresses.sorted { lhs, rhs in
            priority(for: lhs.name) < priority(for: rhs.name)
        }
    }

    private static func priority(for name: String) -> (Int, String) {
        if name == "en0" { return (0, name) }
        if name.hasPrefix("bridge") { return (1, name) }
        if name.hasPrefix("en") { return (2, name) }
        return (3, name)
    }

    static func qrImage(for payload: String, size: CGFloat = 220) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator"),
              let data = payload.data(using: .utf8) else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(1, floor(size / max(extent.width, extent.height)))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Bridges Android Debug Bridge (ADB) for USB reverse port-forwarding (`tcp:8765`, `tcp:8766`).
enum AndroidADBBridge {
    struct SetupResult {
        let adbPath: String?
        let devices: [AndroidADBDevice]
        let connectedSerial: String?
        let errorMessage: String?
    }

    static func setupUSBReverse(completion: @escaping (SetupResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let adbPath = AndroidLinkSupport.adbExecutablePath() else {
                DispatchQueue.main.async {
                    completion(SetupResult(adbPath: nil, devices: [], connectedSerial: nil, errorMessage: "missing_adb"))
                }
                return
            }

            let devicesResult = Shell.run(adbPath, ["devices", "-l"])
            let devices = AndroidLinkSupport.parseADBDevices(devicesResult.output)
            guard let active = devices.first(where: { $0.state == "device" }) else {
                DispatchQueue.main.async {
                    completion(SetupResult(adbPath: adbPath, devices: devices, connectedSerial: nil, errorMessage: "no_device"))
                }
                return
            }

            let control = Shell.run(adbPath, [
                "-s", active.serial, "reverse",
                "tcp:\(AndroidLinkSupport.controlPort)",
                "tcp:\(AndroidLinkSupport.controlPort)"
            ])
            let stream = Shell.run(adbPath, [
                "-s", active.serial, "reverse",
                "tcp:\(AndroidLinkSupport.screenPort)",
                "tcp:\(AndroidLinkSupport.screenPort)"
            ])
            let ok = control.status == 0 && stream.status == 0
            let err = ok ? nil : (stream.output.isEmpty ? control.output : stream.output)
            DispatchQueue.main.async {
                completion(SetupResult(adbPath: adbPath,
                                       devices: devices,
                                       connectedSerial: ok ? active.serial : nil,
                                       errorMessage: err))
            }
        }
    }

    static func refreshStatus(completion: @escaping (String?, [AndroidADBDevice]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            guard let adbPath = AndroidLinkSupport.adbExecutablePath() else {
                DispatchQueue.main.async { completion(nil, []) }
                return
            }
            let result = Shell.run(adbPath, ["devices", "-l"])
            let devices = AndroidLinkSupport.parseADBDevices(result.output)
            DispatchQueue.main.async { completion(adbPath, devices) }
        }
    }
}

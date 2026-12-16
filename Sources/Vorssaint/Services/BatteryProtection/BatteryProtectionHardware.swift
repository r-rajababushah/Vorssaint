// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import IOKit
import IOKit.ps

enum BatteryProtectionHardwareError: Error {
    case unsupported
    case invalidLimit
    case writeFailed
}

/// Strictly scoped battery charging controller backed by AppleSMC and IOKit
/// SmartBattery telemetry. Only touches recognized charge-limit or charging
/// inhibit keys (`BCLM`, `CH0B`/`CH0C`, `CHWA`); exposes no arbitrary SMC writes.
final class BatteryProtectionHardware {
    private let client: SMCClient

    init?() {
        guard let client = SMCClient() else { return nil }
        self.client = client
    }

    static func detectBackend(using client: SMCClient) -> BatteryProtectionBackend {
        if let bclm = client.key(named: "BCLM"), bclm.dataSize == 1,
           bclm.dataType == "ui8 " || bclm.dataType == "hex_" {
            return .bclm
        }
        if client.key(named: "CH0B") != nil || client.key(named: "CH0C") != nil {
            return .ch0bInhibit
        }
        if let chwa = client.key(named: "CHWA"), chwa.dataSize == 1 {
            return .chwa80
        }
        return .unsupported
    }

    static func currentBackend() -> BatteryProtectionBackend {
        guard let client = SMCClient() else { return .unsupported }
        return detectBackend(using: client)
    }

    static func readOnlyStatus() -> BatteryProtectionStatus? {
        guard let hw = BatteryProtectionHardware() else { return nil }
        return hw.readStatus(targetDisplayPercent: 100)
    }

    static func readTelemetry() -> BatteryTelemetry? {
        let smart = readSmartBatteryDictionary()
        var uiPercent: Int?
        var isCharging = smart?["IsCharging"] as? Bool ?? false
        var externalConnected = smart?["ExternalConnected"] as? Bool ?? false

        if let batteryData = smart?["BatteryData"] as? [String: Any],
           let uiSoc = batteryData["UISoc"] as? Int {
            uiPercent = uiSoc
        }
        let rawSoc = (smart?["BatteryData"] as? [String: Any])?["StateOfCharge"] as? Int

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let listRef = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() {
            let list = listRef as [CFTypeRef]
            if let first = list.first,
               let desc = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any] {
                if uiPercent == nil {
                    let current = desc["Current Capacity"] as? Int ?? 0
                    let maxCap = desc["Max Capacity"] as? Int ?? 100
                    uiPercent = maxCap > 0 ? Int((Double(current) / Double(maxCap) * 100).rounded()) : current
                }
                isCharging = desc["Is Charging"] as? Bool ?? isCharging
                let state = desc["Power Source State"] as? String ?? ""
                if state == "AC Power" { externalConnected = true }
                let onBattery = state == "Battery Power"
                return BatteryTelemetry(
                    uiPercent: uiPercent ?? 0,
                    rawSocPercent: rawSoc,
                    isCharging: isCharging,
                    externalConnected: externalConnected,
                    isOnBattery: onBattery
                )
            }
        }

        guard let percent = uiPercent else { return nil }
        return BatteryTelemetry(
            uiPercent: percent,
            rawSocPercent: rawSoc,
            isCharging: isCharging,
            externalConnected: externalConnected,
            isOnBattery: !externalConnected
        )
    }

    func readStatus(targetDisplayPercent: Int) -> BatteryProtectionStatus {
        let backend = Self.detectBackend(using: client)
        let chimInhibited = readFlagByte("CHIM") == 1
        switch backend {
        case .bclm:
            let byte = readSingleByte("BCLM")
            return BatteryProtectionStatus(
                backend: .bclm,
                hardwareLimitByte: byte,
                chargingInhibited: chimInhibited,
                targetDisplayPercent: targetDisplayPercent,
                appliedRawLimit: byte
            )
        case .ch0bInhibit:
            let ch0b = readSingleByte("CH0B") ?? 0
            let ch0c = readSingleByte("CH0C") ?? 0
            let inhibited = (ch0b & 0x02) != 0 || ch0c != 0 || chimInhibited
            return BatteryProtectionStatus(
                backend: .ch0bInhibit,
                hardwareLimitByte: ch0b,
                chargingInhibited: inhibited,
                targetDisplayPercent: targetDisplayPercent,
                appliedRawLimit: inhibited ? targetDisplayPercent : 100
            )
        case .chwa80:
            let enabled80 = (readSingleByte("CHWA") ?? 0) == 1
            return BatteryProtectionStatus(
                backend: .chwa80,
                hardwareLimitByte: enabled80 ? 80 : 100,
                chargingInhibited: chimInhibited,
                targetDisplayPercent: targetDisplayPercent,
                appliedRawLimit: enabled80 ? 80 : 100
            )
        case .unsupported:
            return BatteryProtectionStatus(
                backend: .unsupported,
                hardwareLimitByte: nil,
                chargingInhibited: chimInhibited,
                targetDisplayPercent: targetDisplayPercent,
                appliedRawLimit: nil
            )
        }
    }

    func applyLimit(rawPercent: Int, inhibitCharging: Bool) throws -> BatteryProtectionStatus {
        guard BatteryProtectionPolicy.validRawLimit(rawPercent) else {
            throw BatteryProtectionHardwareError.invalidLimit
        }
        let backend = Self.detectBackend(using: client)
        switch backend {
        case .bclm:
            guard let bclm = client.key(named: "BCLM"), bclm.dataSize == 1 else {
                throw BatteryProtectionHardwareError.unsupported
            }
            let targetByte = UInt8(rawPercent)
            try writeVerifiedSingleByte(targetByte, to: bclm)
            return readStatus(targetDisplayPercent: rawPercent)

        case .ch0bInhibit:
            let inhibitByte: UInt8 = (rawPercent < 100 && inhibitCharging) ? 0x02 : 0x00
            var wroteAny = false
            if let ch0b = client.key(named: "CH0B"), ch0b.dataSize == 1 {
                try client.writeBytes([inhibitByte], to: ch0b)
                wroteAny = true
            }
            if let ch0c = client.key(named: "CH0C"), ch0c.dataSize == 1 {
                try client.writeBytes([inhibitByte], to: ch0c)
                wroteAny = true
            }
            guard wroteAny else { throw BatteryProtectionHardwareError.unsupported }
            Thread.sleep(forTimeInterval: 0.05)
            return readStatus(targetDisplayPercent: rawPercent)

        case .chwa80:
            guard let chwa = client.key(named: "CHWA"), chwa.dataSize == 1 else {
                throw BatteryProtectionHardwareError.unsupported
            }
            let targetByte: UInt8 = rawPercent <= 85 ? 0x01 : 0x00
            try writeVerifiedSingleByte(targetByte, to: chwa)
            return readStatus(targetDisplayPercent: targetByte == 1 ? 80 : 100)

        case .unsupported:
            throw BatteryProtectionHardwareError.unsupported
        }
    }

    func restoreFullCharging() -> Bool {
        (try? applyLimit(rawPercent: 100, inhibitCharging: false)) != nil
    }

    private func writeVerifiedSingleByte(_ value: UInt8, to key: SMCClient.Key) throws {
        var lastError: Error = BatteryProtectionHardwareError.writeFailed
        for _ in 0..<4 {
            do {
                try client.writeBytes([value], to: key)
                Thread.sleep(forTimeInterval: 0.05)
                if let readBack = client.readBytes(key), readBack.first == value {
                    return
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func readSingleByte(_ name: String) -> Int? {
        guard let key = client.key(named: name),
              let bytes = client.readBytes(key),
              let first = bytes.first else { return nil }
        return Int(first)
    }

    private func readFlagByte(_ name: String) -> Int? {
        readSingleByte(name)
    }

    private static func readSmartBatteryDictionary() -> [String: Any]? {
        let matching = IOServiceMatching("AppleSmartBattery")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return dict
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum BatteryProtectionMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case off
    case maximum80
    case balanced90
    case custom

    var id: String { rawValue }

    static func sanitized(_ raw: String?) -> BatteryProtectionMode {
        raw.flatMap(BatteryProtectionMode.init(rawValue:)) ?? .balanced90
    }
}

enum BatteryProtectionBackend: String, Codable, Equatable, Sendable {
    case bclm
    case ch0bInhibit
    case chwa80
    case unsupported
}

struct BatteryProtectionStatus: Codable, Equatable, Sendable {
    let backend: BatteryProtectionBackend
    let hardwareLimitByte: Int?
    let chargingInhibited: Bool
    let targetDisplayPercent: Int
    let appliedRawLimit: Int?
}

struct BatteryProtectionActionResult: Codable, Equatable, Sendable {
    let succeeded: Bool
    let status: BatteryProtectionStatus?
    let error: String?
}

struct BatteryTelemetry: Equatable, Sendable {
    let uiPercent: Int
    let rawSocPercent: Int?
    let isCharging: Bool
    let externalConnected: Bool
    let isOnBattery: Bool
}

enum BatteryProtectionPolicy {
    static let defaultTargetPercent = 90
    static let balancedTargetPercent = 90
    static let maximumTargetPercent = 80
    static let allowedCustomRange = 60...95
    static let presetPercents = [80, 85, 90, 95]
    static let intelUISocDefaultOffset = 3
    static let hysteresisDropPercent = 3
    static let minSMCLimitByte = 50
    static let maxProtectedSMCLimitByte = 97

    static func sanitizedTargetPercent(_ value: Int) -> Int {
        guard value > 0 else { return defaultTargetPercent }
        return min(allowedCustomRange.upperBound, max(allowedCustomRange.lowerBound, value))
    }

    static func validRawLimit(_ rawPercent: Int) -> Bool {
        rawPercent == 100 || (minSMCLimitByte...maxProtectedSMCLimitByte).contains(rawPercent)
    }

    static func resolvedDisplayTarget(enabled: Bool,
                                      mode: BatteryProtectionMode,
                                      customPercent: Int,
                                      topUpOnce: Bool) -> Int {
        guard enabled, !topUpOnce else { return 100 }
        switch mode {
        case .off:
            return 100
        case .maximum80:
            return maximumTargetPercent
        case .balanced90:
            return balancedTargetPercent
        case .custom:
            return sanitizedTargetPercent(customPercent)
        }
    }

    /// Maps the desired macOS displayed stop percentage onto the raw SMC `BCLM`
    /// ceiling byte. Intel T2 MacBooks display `UISoc` ~2–4% above the hardware
    /// `StateOfCharge` checked by `BCLM`, so calibrating prevents creeping above
    /// the user's chosen limit (e.g. stopping at 90% instead of 93–94%).
    static func calibratedSMCLimit(targetDisplayPercent: Int,
                                   uiSocPercent: Int?,
                                   rawSocPercent: Int?) -> Int {
        if targetDisplayPercent >= 100 { return 100 }
        let clampedTarget = sanitizedTargetPercent(targetDisplayPercent)
        let offset: Int
        if let ui = uiSocPercent, let raw = rawSocPercent,
           (1...100).contains(ui), (1...100).contains(raw) {
            let delta = ui - raw
            if (1...5).contains(delta) {
                offset = min(4, max(2, delta))
            } else {
                offset = intelUISocDefaultOffset
            }
        } else {
            offset = intelUISocDefaultOffset
        }
        return min(maxProtectedSMCLimitByte, max(minSMCLimitByte, clampedTarget - offset))
    }

    /// Software charging-inhibit state machine with 3% hysteresis for SMC hosts
    /// that expose `CH0B`/`CH0C` instead of `BCLM`.
    static func shouldInhibitCharging(enabled: Bool,
                                      topUpOnce: Bool,
                                      uiPercent: Int?,
                                      targetPercent: Int,
                                      currentlyInhibited: Bool) -> Bool {
        guard enabled, !topUpOnce, targetPercent < 100, let uiPercent else {
            return false
        }
        let target = sanitizedTargetPercent(targetPercent)
        if uiPercent >= target { return true }
        if currentlyInhibited && uiPercent > max(1, target - hysteresisDropPercent) {
            return true
        }
        return false
    }

    static func encode(_ result: BatteryProtectionActionResult) -> Data {
        (try? JSONEncoder().encode(result))
            ?? Data(#"{"succeeded":false,"error":"encodeFailed"}"#.utf8)
    }

    static func decode(_ data: Data) -> BatteryProtectionActionResult? {
        try? JSONDecoder().decode(BatteryProtectionActionResult.self, from: data)
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Foundation
import IOKit.ps
import os
import ServiceManagement

/// Manages hardware charging limits (default 90% on supported MacBooks) via
/// Vorssaint's privileged LaunchDaemon (`com.vorssaint.utils.fan-control`),
/// keeping SMC `BCLM` / inhibit flags enforced across wake, AC plug cycles,
/// and macOS powerd resets.
@MainActor
final class BatteryProtectionService: ObservableObject {
    static let shared = BatteryProtectionService()

    @Published private(set) var accessState: FanControlService.AccessState = .notRegistered
    @Published private(set) var backend: BatteryProtectionBackend = .unsupported
    @Published private(set) var telemetry: BatteryTelemetry?
    @Published private(set) var hardwareStatus: BatteryProtectionStatus?
    @Published private(set) var isWorking = false
    @Published private(set) var helperError = false
    @Published private(set) var lastAppliedTargetPercent: Int = 100
    @Published private(set) var lastAppliedRawLimit: Int?

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vorssaint",
                                    category: "BatteryProtection")

    private var connection: NSXPCConnection?
    private var monitorTimer: Timer?
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var observingSystemState = false
    private var deferredInitialEnforcement = false
    private var activeRequestToken: UUID?
    private var isStarting = false

    private static var appService: SMAppService {
        SMAppService.daemon(plistName: FanControlIdentifiers.plistName)
    }

    private static var helperVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "VorssaintFanControlHelperVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            ?? AppInfo.version
    }

    private init() {
        refreshAccessState()
        backend = BatteryProtectionHardware.currentBackend()
    }

    // MARK: - Preferences

    var isEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: DefaultsKey.batteryProtectionEnabled) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.batteryProtectionEnabled)
            if !newValue {
                UserDefaults.standard.set(false, forKey: DefaultsKey.batteryProtectionTopUpOnce)
            }
            objectWillChange.send()
            syncWithPreferences()
        }
    }

    var mode: BatteryProtectionMode {
        get {
            BatteryProtectionMode.sanitized(UserDefaults.standard.string(forKey: DefaultsKey.batteryProtectionMode))
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: DefaultsKey.batteryProtectionMode)
            switch newValue {
            case .off:
                isEnabled = false
                return
            case .balanced90:
                UserDefaults.standard.set(BatteryProtectionPolicy.balancedTargetPercent,
                                          forKey: DefaultsKey.batteryProtectionLimitPercent)
            case .maximum80:
                UserDefaults.standard.set(BatteryProtectionPolicy.maximumTargetPercent,
                                          forKey: DefaultsKey.batteryProtectionLimitPercent)
            case .custom:
                let current = UserDefaults.standard.integer(forKey: DefaultsKey.batteryProtectionLimitPercent)
                UserDefaults.standard.set(BatteryProtectionPolicy.sanitizedTargetPercent(current),
                                          forKey: DefaultsKey.batteryProtectionLimitPercent)
            }
            if !isEnabled {
                UserDefaults.standard.set(true, forKey: DefaultsKey.batteryProtectionEnabled)
            }
            objectWillChange.send()
            syncWithPreferences()
        }
    }

    var customLimitPercent: Int {
        get {
            BatteryProtectionPolicy.sanitizedTargetPercent(
                UserDefaults.standard.integer(forKey: DefaultsKey.batteryProtectionLimitPercent)
            )
        }
        set {
            let clamped = BatteryProtectionPolicy.sanitizedTargetPercent(newValue)
            UserDefaults.standard.set(clamped, forKey: DefaultsKey.batteryProtectionLimitPercent)
            if mode == .off || !isEnabled {
                UserDefaults.standard.set(BatteryProtectionMode.custom.rawValue,
                                          forKey: DefaultsKey.batteryProtectionMode)
                UserDefaults.standard.set(true, forKey: DefaultsKey.batteryProtectionEnabled)
            } else if clamped == BatteryProtectionPolicy.maximumTargetPercent {
                UserDefaults.standard.set(BatteryProtectionMode.maximum80.rawValue,
                                          forKey: DefaultsKey.batteryProtectionMode)
            } else if clamped == BatteryProtectionPolicy.balancedTargetPercent {
                UserDefaults.standard.set(BatteryProtectionMode.balanced90.rawValue,
                                          forKey: DefaultsKey.batteryProtectionMode)
            } else {
                UserDefaults.standard.set(BatteryProtectionMode.custom.rawValue,
                                          forKey: DefaultsKey.batteryProtectionMode)
            }
            objectWillChange.send()
            syncWithPreferences()
        }
    }

    var topUpOnce: Bool {
        get { UserDefaults.standard.bool(forKey: DefaultsKey.batteryProtectionTopUpOnce) }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.batteryProtectionTopUpOnce)
            objectWillChange.send()
            syncWithPreferences()
        }
    }

    var effectiveDisplayTargetPercent: Int {
        BatteryProtectionPolicy.resolvedDisplayTarget(
            enabled: isEnabled && AppFeature.batteryProtection.isAvailable,
            mode: mode,
            customPercent: customLimitPercent,
            topUpOnce: topUpOnce
        )
    }

    var isSupportedHardware: Bool {
        PowerSampler.hasInternalBattery && backend != .unsupported
    }

    // MARK: - Lifecycle & Enforcement

    func syncWithPreferences() {
        refreshAccessState()
        backend = BatteryProtectionHardware.currentBackend()
        telemetry = BatteryProtectionHardware.readTelemetry()
        hardwareStatus = BatteryProtectionHardware.readOnlyStatus()

        guard AppFeature.batteryProtection.isAvailable else {
            stopObservers()
            if hardwareStatus?.hardwareLimitByte != 100, accessState == .enabled {
                sendRestoreFullCharging()
            }
            return
        }

        guard isSupportedHardware else {
            stopObservers()
            return
        }

        // Automatically clear single-charge override once unplugged after reaching ~99%+.
        if topUpOnce, let t = telemetry, !t.externalConnected, t.uiPercent >= 98 {
            UserDefaults.standard.set(false, forKey: DefaultsKey.batteryProtectionTopUpOnce)
        }

        if isEnabled || topUpOnce {
            ensureObserversRunning()
        } else {
            stopObservers()
        }

        enforceCurrentPolicyIfAuthorized(forceXPC: true)
    }

    func refresh() {
        refreshAccessState()
        backend = BatteryProtectionHardware.currentBackend()
        telemetry = BatteryProtectionHardware.readTelemetry()
        hardwareStatus = BatteryProtectionHardware.readOnlyStatus()
        if accessState == .enabled {
            enforceCurrentPolicyIfAuthorized(forceXPC: false)
        }
    }

    func authorize() {
        refreshAccessState()
        switch accessState {
        case .requiresApproval:
            SMAppService.openSystemSettingsLoginItems()
        case .enabled:
            if helperError {
                reRegisterHelper(current: Self.helperVersion)
            } else {
                enforceCurrentPolicyIfAuthorized(forceXPC: true)
            }
        case .unavailable:
            helperError = true
        case .notRegistered:
            isWorking = true
            do {
                try Self.appService.register()
                UserDefaults.standard.set(Self.helperVersion,
                                          forKey: DefaultsKey.fanControlHelperVersion)
                refreshAccessState()
                isWorking = false
                if accessState == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else if accessState == .enabled {
                    enforceCurrentPolicyIfAuthorized(forceXPC: true)
                }
            } catch {
                isWorking = false
                refreshAccessState()
                if accessState == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else {
                    helperError = true
                }
            }
        }
    }

    /// Used by `vorssaint --uninstall` cleanly from the command line.
    nonisolated static func restoreForRemoval() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        guard SMAppService.daemon(plistName: FanControlIdentifiers.plistName).status == .enabled else { return }
        let connection = NSXPCConnection(machServiceName: FanControlIdentifiers.helperID,
                                         options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: FanControlXPCProtocol.self)
        connection.activate()
        defer { connection.invalidate() }
        let done = DispatchSemaphore(value: 0)
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in done.signal() } as? FanControlXPCProtocol
        proxy?.restoreBatteryCharging { _ in done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: - Private XPC & Calibration

    private func refreshAccessState() {
        if Bundle.main.bundleIdentifier == nil {
            accessState = .notRegistered
            return
        }
        switch Self.appService.status {
        case .enabled:
            accessState = .enabled
        case .requiresApproval:
            accessState = .requiresApproval
        case .notRegistered:
            accessState = .notRegistered
        case .notFound:
            accessState = .unavailable
        @unknown default:
            accessState = .unavailable
        }
    }

    private func enforceCurrentPolicyIfAuthorized(forceXPC: Bool) {
        refreshAccessState()
        guard accessState == .enabled else { return }
        guard isSupportedHardware else { return }

        telemetry = BatteryProtectionHardware.readTelemetry()
        let status = BatteryProtectionHardware.readOnlyStatus()
        hardwareStatus = status

        let target = effectiveDisplayTargetPercent
        let calibratedRaw: Int
        let inhibit: Bool

        switch backend {
        case .bclm:
            calibratedRaw = BatteryProtectionPolicy.calibratedSMCLimit(
                targetDisplayPercent: target,
                uiSocPercent: telemetry?.uiPercent,
                rawSocPercent: telemetry?.rawSocPercent
            )
            inhibit = false
            if !forceXPC, let currentRaw = status?.hardwareLimitByte, currentRaw == calibratedRaw {
                lastAppliedTargetPercent = target
                lastAppliedRawLimit = currentRaw
                return
            }

        case .ch0bInhibit:
            calibratedRaw = target >= 100 ? 100 : BatteryProtectionPolicy.sanitizedTargetPercent(target)
            inhibit = BatteryProtectionPolicy.shouldInhibitCharging(
                enabled: isEnabled && AppFeature.batteryProtection.isAvailable,
                topUpOnce: topUpOnce,
                uiPercent: telemetry?.uiPercent,
                targetPercent: target,
                currentlyInhibited: status?.chargingInhibited ?? false
            )
            if !forceXPC, let currentInhibited = status?.chargingInhibited, currentInhibited == inhibit {
                lastAppliedTargetPercent = target
                lastAppliedRawLimit = calibratedRaw
                return
            }

        case .chwa80:
            calibratedRaw = target <= 85 ? 80 : 100
            inhibit = false
            if !forceXPC, let currentRaw = status?.hardwareLimitByte, currentRaw == calibratedRaw {
                lastAppliedTargetPercent = target
                lastAppliedRawLimit = currentRaw
                return
            }

        case .unsupported:
            return
        }

        if target >= 100 {
            sendRestoreFullCharging()
        } else {
            let registered = UserDefaults.standard.string(forKey: DefaultsKey.fanControlHelperVersion) ?? ""
            if AppFeature.fanControl.isAvailable, registered != Self.helperVersion, !deferredInitialEnforcement {
                // Allow FanControlService's launch repair to swap stale helper versions cleanly,
                // then enforce the charging limit immediately after.
                deferredInitialEnforcement = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                    self?.enforceCurrentPolicyIfAuthorized(forceXPC: true)
                }
                return
            }
            sendApplyLimit(rawPercent: calibratedRaw, displayTarget: target, inhibitCharging: inhibit)
        }
    }

    private func sendApplyLimit(rawPercent: Int, displayTarget: Int, inhibitCharging: Bool) {
        guard let proxy = makeProxy() else {
            helperError = true
            return
        }
        isWorking = true
        let token = UUID()
        activeRequestToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, self.activeRequestToken == token else { return }
            self.activeRequestToken = nil
            self.isWorking = false
            self.handleXPCFailure()
        }
        proxy.applyBatteryProtectionLimit(rawPercent, inhibitCharging: inhibitCharging) { [weak self] data in
            Task { @MainActor in
                guard let self, self.activeRequestToken == token else { return }
                self.activeRequestToken = nil
                self.isWorking = false
                guard let decoded = BatteryProtectionPolicy.decode(data), decoded.succeeded else {
                    self.handleXPCFailure()
                    return
                }
                self.helperError = false
                self.hardwareStatus = decoded.status
                self.lastAppliedTargetPercent = displayTarget
                self.lastAppliedRawLimit = decoded.status?.appliedRawLimit ?? rawPercent
                Self.log.notice("Applied battery limit: target=\(displayTarget)% raw=\(decoded.status?.appliedRawLimit ?? rawPercent)% inhibit=\(inhibitCharging)")
            }
        }
    }

    private func sendRestoreFullCharging() {
        guard let proxy = makeProxy() else {
            helperError = true
            return
        }
        isWorking = true
        let token = UUID()
        activeRequestToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, self.activeRequestToken == token else { return }
            self.activeRequestToken = nil
            self.isWorking = false
            self.handleXPCFailure()
        }
        proxy.restoreBatteryCharging { [weak self] data in
            Task { @MainActor in
                guard let self, self.activeRequestToken == token else { return }
                self.activeRequestToken = nil
                self.isWorking = false
                guard let decoded = BatteryProtectionPolicy.decode(data), decoded.succeeded else {
                    self.handleXPCFailure()
                    return
                }
                self.helperError = false
                self.hardwareStatus = decoded.status
                self.lastAppliedTargetPercent = 100
                self.lastAppliedRawLimit = decoded.status?.appliedRawLimit ?? 100
                Self.log.notice("Restored full battery charging (100%)")
            }
        }
    }

    private func handleXPCFailure() {
        activeRequestToken = nil
        isWorking = false
        connection?.invalidate()
        connection = nil
        let current = Self.helperVersion
        let registered = UserDefaults.standard.string(forKey: DefaultsKey.fanControlHelperVersion)
        Self.log.warning("Battery protection XPC failed (registered=\(registered ?? "nil", privacy: .public), current=\(current, privacy: .public))")
        if accessState == .enabled {
            isWorking = true
            HelperRegistrationCoordinator.shared.recoverIfNeeded(allowWhenVersionMatches: true) { [weak self] ok in
                guard let self else { return }
                self.refreshAccessState()
                self.isWorking = false
                if ok {
                    self.helperError = false
                    self.enforceCurrentPolicyIfAuthorized(forceXPC: true)
                } else {
                    self.helperError = true
                }
            }
            return
        }
        helperError = true
    }

    private func reRegisterHelper(current _: String) {
        isWorking = true
        connection?.invalidate()
        connection = nil
        HelperRegistrationCoordinator.shared.recoverIfNeeded(allowWhenVersionMatches: true) { [weak self] ok in
            guard let self else { return }
            self.refreshAccessState()
            self.isWorking = false
            if ok {
                self.helperError = false
                self.enforceCurrentPolicyIfAuthorized(forceXPC: true)
            } else {
                self.helperError = true
            }
        }
    }

    private func makeProxy() -> FanControlXPCProtocol? {
        guard accessState == .enabled, !HelperRegistrationCoordinator.shared.isReRegistering else { return nil }
        if connection == nil {
            let conn = NSXPCConnection(machServiceName: FanControlIdentifiers.helperID,
                                       options: .privileged)
            conn.remoteObjectInterface = NSXPCInterface(with: FanControlXPCProtocol.self)
            conn.setCodeSigningRequirement(FanControlIdentifiers.helperCodeRequirement)
            conn.invalidationHandler = { [weak self] in
                Task { @MainActor in
                    self?.connection = nil
                }
            }
            conn.activate()
            connection = conn
        }
        return connection?.remoteObjectProxyWithErrorHandler { [weak self] _ in
            Task { @MainActor in
                self?.handleXPCFailure()
            }
        } as? FanControlXPCProtocol
    }

    // MARK: - Power Source & Wake Observers

    private func ensureObserversRunning() {
        if !observingSystemState {
            observingSystemState = true
            NSWorkspace.shared.notificationCenter.addObserver(
                self,
                selector: #selector(handleWake),
                name: NSWorkspace.didWakeNotification,
                object: nil
            )
        }
        if powerSourceRunLoopSource == nil {
            let context = Unmanaged.passUnretained(self).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource({ ctx in
                guard let ctx else { return }
                let service = Unmanaged<BatteryProtectionService>.fromOpaque(ctx).takeUnretainedValue()
                Task { @MainActor in
                    service.handlePowerSourceChanged()
                }
            }, context)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                powerSourceRunLoopSource = source
            }
        }
        if monitorTimer == nil {
            let timer = Timer(timeInterval: 45, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.handlePeriodicCheck()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            monitorTimer = timer
        }
    }

    private func stopObservers() {
        if observingSystemState {
            NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didWakeNotification, object: nil)
            observingSystemState = false
        }
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = nil
        }
        monitorTimer?.invalidate()
        monitorTimer = nil
    }

    @objc private func handleWake() {
        enforceCurrentPolicyIfAuthorized(forceXPC: true)
    }

    private func handlePowerSourceChanged() {
        telemetry = BatteryProtectionHardware.readTelemetry()
        hardwareStatus = BatteryProtectionHardware.readOnlyStatus()
        if topUpOnce, let t = telemetry, !t.externalConnected, t.uiPercent >= 98 {
            UserDefaults.standard.set(false, forKey: DefaultsKey.batteryProtectionTopUpOnce)
        }
        enforceCurrentPolicyIfAuthorized(forceXPC: false)
    }

    private func handlePeriodicCheck() {
        telemetry = BatteryProtectionHardware.readTelemetry()
        hardwareStatus = BatteryProtectionHardware.readOnlyStatus()
        guard telemetry?.externalConnected == true else { return }
        enforceCurrentPolicyIfAuthorized(forceXPC: false)
    }
}

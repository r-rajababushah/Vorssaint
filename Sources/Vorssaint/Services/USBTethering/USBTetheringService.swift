// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Foundation
import IOKit
import Network
import os
import ServiceManagement

/// Manages Android-to-Mac USB tethering across three complementary tiers:
/// 1. Native macOS CDC-NCM / CDC-ECM monitor & DHCP renewal (`enX`)
/// 2. Privileged userspace RNDIS <-> `feth` virtual Ethernet bridge (`com.vorssaint.utils.fan-control`)
/// 3. ADB USB Proxy (`127.0.0.1:8767`) + one-tap Android Tethering Settings trigger
@MainActor
final class USBTetheringService: ObservableObject {
    static let shared = USBTetheringService()

    @Published private(set) var accessState: FanControlService.AccessState = .notRegistered
    @Published private(set) var devices: [USBTetheringDeviceInfo] = []
    @Published private(set) var helperStatus: USBTetheringStatus?
    @Published private(set) var adbDevices: [AndroidADBDevice] = []
    @Published private(set) var adbPath: String?

    @Published private(set) var connectionKind: USBTetheringConnectionKind = .none
    @Published private(set) var sessionState: USBTetheringSessionState = .idle
    @Published private(set) var activeInterfaceName: String = ""
    @Published private(set) var activeDHCP: USBTetheringDHCPInfo?
    @Published private(set) var defaultRouteOverUSB = false
    @Published private(set) var rxBytes: UInt64 = 0
    @Published private(set) var txBytes: UInt64 = 0
    @Published private(set) var downloadBytesPerSec: Double = 0
    @Published private(set) var uploadBytesPerSec: Double = 0

    @Published private(set) var adbProxyRunning = false
    @Published private(set) var adbProxySerial: String?
    @Published private(set) var adbProxySystemApplied = false

    @Published private(set) var isWorking = false
    @Published private(set) var helperError = false
    @Published private(set) var statusBanner: String?
    @Published private(set) var lastError: String?

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vorssaint",
                                    category: "USBTethering")

    private var connection: NSXPCConnection?
    private var deferredInitialPoll = false
    private var actionXPCToken: UUID?
    private var statusXPCToken: UUID?

    private var pollTimer: Timer?
    private var uiSubscribers = 0
    private var usbNotifyPort: IONotificationPortRef?
    private var usbMatchedIterator: io_iterator_t = 0
    private var usbTerminatedIterator: io_iterator_t = 0
    private var wakeObserver: NSObjectProtocol?

    private var manuallyStoppedLocationIDs: Set<UInt64> = []
    private var lastAutoStartedLocationID: UInt64?
    private var lastTrafficSample: (iface: String, rx: UInt64, tx: UInt64, time: Date)?
    private var lastADBProbeDate: Date = .distantPast
    private var isRefreshing = false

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
    }

    // MARK: - Preferences

    var isEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: DefaultsKey.usbTetheringEnabled) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.usbTetheringEnabled)
            objectWillChange.send()
            syncWithPreferences()
        }
    }

    var autoStart: Bool {
        get {
            UserDefaults.standard.object(forKey: DefaultsKey.usbTetheringAutoStart) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.usbTetheringAutoStart)
            objectWillChange.send()
            if newValue {
                manuallyStoppedLocationIDs.removeAll()
                refreshNow()
            }
        }
    }

    var preferUSBRoute: Bool {
        get {
            UserDefaults.standard.object(forKey: DefaultsKey.usbTetheringPreferRoute) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.usbTetheringPreferRoute)
            objectWillChange.send()
        }
    }

    var adbSystemProxy: Bool {
        get {
            UserDefaults.standard.object(forKey: DefaultsKey.usbTetheringADBSystemProxy) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.usbTetheringADBSystemProxy)
            objectWillChange.send()
            if adbProxyRunning {
                applyHelperLocalProxy(enable: newValue)
            }
        }
    }

    var primaryDevice: USBTetheringDeviceInfo? {
        if let activeID = helperStatus?.activeLocationID, activeID != 0,
           let matching = devices.first(where: { $0.locationID == activeID }) {
            return matching
        }
        if let rndis = devices.first(where: { $0.mode == .rndis }) { return rndis }
        if let native = devices.first(where: { $0.mode.isNativeEthernet }) { return native }
        if let adb = devices.first(where: { $0.hasADB }) { return adb }
        return devices.first
    }

    var authorizedADBSerial: String? {
        adbDevices.first(where: { $0.state == "device" })?.serial
    }

    // MARK: - Lifecycle

    func syncWithPreferences() {
        refreshAccessState()
        guard AppFeature.usbTethering.isAvailable, isEnabled else {
            stopAllObservers()
            if helperStatus?.sessionState == .connected || helperStatus?.sessionState == .starting || helperStatus?.sessionState == .configuringDHCP {
                stopTethering(markManual: false)
            }
            if adbProxyRunning || adbProxySystemApplied {
                stopADBProxy()
            }
            return
        }

        ensureUSBNotificationsRunning()
        let current = Self.helperVersion
        let registered = UserDefaults.standard.string(forKey: DefaultsKey.fanControlHelperVersion) ?? ""
        if accessState == .enabled, AppFeature.fanControl.isAvailable, registered != current, !deferredInitialPoll {
            // Let FanControlService's launch repair finish unregister/register cleanly first
            // so launchd does not hit two concurrent helper resets at startup.
            deferredInitialPoll = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
                self?.refreshNow(forceADB: true)
            }
            return
        }
        refreshNow(forceADB: true)
    }

    func stop() {
        stopAllObservers()
        if helperStatus?.sessionState == .connected
            || helperStatus?.sessionState == .starting
            || helperStatus?.sessionState == .configuringDHCP
            || helperStatus?.adbSystemProxyApplied == true {
            stopTethering(markManual: false)
        }
        if adbProxyRunning || adbProxySystemApplied {
            stopADBProxy()
        }
    }

    func beginUIRefresh() {
        uiSubscribers += 1
        ensurePollTimerRunning()
        refreshNow(forceADB: true)
    }

    func endUIRefresh() {
        uiSubscribers = max(0, uiSubscribers - 1)
        updatePollTimerNeed()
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
                refreshNow(forceADB: true)
            }
        case .unavailable:
            helperError = true
        case .notRegistered:
            isWorking = true
            do {
                try Self.appService.register()
                UserDefaults.standard.set(Self.helperVersion, forKey: DefaultsKey.fanControlHelperVersion)
                refreshAccessState()
                isWorking = false
                if accessState == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else if accessState == .enabled {
                    helperError = false
                    refreshNow(forceADB: true)
                }
            } catch {
                isWorking = false
                refreshAccessState()
                if accessState == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                } else {
                    helperError = true
                    lastError = error.localizedDescription
                }
            }
        }
    }

    /// Used by `Vorssaint --uninstall` and termination cleanup.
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
        proxy?.stopUSBTethering { _ in
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: - Actions

    func refreshNow(forceADB: Bool = false) {
        if HelperRegistrationCoordinator.shared.isReRegistering {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.refreshNow()
            }
            return
        }

        let current = Self.helperVersion
        if accessState == .enabled, AppFeature.fanControl.isAvailable,
           (UserDefaults.standard.string(forKey: DefaultsKey.fanControlHelperVersion) ?? "") != current,
           !deferredInitialPoll {
            deferredInitialPoll = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
                self?.refreshNow(forceADB: true)
            }
            return
        }

        guard !isRefreshing else { return }
        isRefreshing = true
        refreshAccessState()

        let shouldProbeADB = forceADB || Date().timeIntervalSince(lastADBProbeDate) >= 4.0
        if shouldProbeADB {
            lastADBProbeDate = Date()
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let scanned = USBTetheringInspector.scanDevices()
            let adbExecutable = shouldProbeADB ? AndroidLinkSupport.adbExecutablePath() : nil
            var foundADBDevices: [AndroidADBDevice]? = nil
            if let adbExecutable {
                let res = Shell.run(adbExecutable, ["devices", "-l"])
                if res.status == 0 {
                    foundADBDevices = AndroidLinkSupport.parseADBDevices(res.output)
                }
            }

            let nativeDevice = scanned.first(where: { $0.mode.isNativeEthernet && !$0.bsdName.isEmpty })
            let nativeStats = nativeDevice.map { USBTetheringInspector.interfaceTrafficBytes(interfaceName: $0.bsdName) }
            let nativeDHCP = nativeDevice.flatMap { USBTetheringInspector.readDHCPInfo(interfaceName: $0.bsdName) }
            let globalState = USBTetheringInspector.globalNetworkState()

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isRefreshing = false
                self.devices = scanned
                if shouldProbeADB {
                    self.adbPath = adbExecutable
                    if let foundADBDevices {
                        self.adbDevices = foundADBDevices
                    } else if adbExecutable == nil {
                        self.adbDevices = []
                    }
                }

                // Clear manual-stop and auto-start suppression when a device unplugs or leaves RNDIS mode.
                let attachedIDs = Set(scanned.map(\.locationID))
                self.manuallyStoppedLocationIDs = self.manuallyStoppedLocationIDs.intersection(attachedIDs)
                if let lastID = self.lastAutoStartedLocationID,
                   !scanned.contains(where: { $0.locationID == lastID && $0.mode == .rndis }) {
                    self.lastAutoStartedLocationID = nil
                }

                // Stop RNDIS if active helper device detached or switched away from RNDIS.
                if let hStatus = self.helperStatus,
                   hStatus.connectionKind == .rndisBridge,
                   (hStatus.sessionState == .connected || hStatus.sessionState == .configuringDHCP || hStatus.sessionState == .starting) {
                    let stillRNDIS = scanned.contains { $0.locationID == hStatus.activeLocationID && $0.mode == .rndis }
                    if !stillRNDIS {
                        self.stopTethering(markManual: false)
                    }
                }

                // Stop ADB proxy if ADB device disconnected completely and Link is not connected over USB.
                if self.adbProxyRunning,
                   shouldProbeADB,
                   self.authorizedADBSerial == nil,
                   !(AndroidLinkService.shared.isConnected && AndroidLinkService.shared.connectionMode == .usb) {
                    self.stopADBProxy()
                }

                if self.accessState == .enabled {
                    if self.isWorking {
                        self.reconcileDerivedState(nativeDevice: nativeDevice, nativeStats: nativeStats, nativeDHCP: nativeDHCP, globalState: globalState)
                    } else {
                        self.fetchHelperStatus(nativeDevice: nativeDevice, nativeStats: nativeStats, nativeDHCP: nativeDHCP, globalState: globalState)
                    }
                } else {
                    self.reconcileDerivedState(nativeDevice: nativeDevice, nativeStats: nativeStats, nativeDHCP: nativeDHCP, globalState: globalState)
                    self.autoStartIfNeeded()
                }

                self.updatePollTimerNeed()
            }
        }
    }

    func startTethering(locationID: UInt64? = nil) {
        lastError = nil
        statusBanner = nil
        refreshAccessState()
        guard accessState == .enabled else {
            authorize()
            return
        }

        let targetDevice: USBTetheringDeviceInfo?
        if let locationID {
            targetDevice = devices.first(where: { $0.locationID == locationID })
        } else {
            targetDevice = primaryDevice
        }

        guard let device = targetDevice else {
            openPhoneTetheringSettings()
            return
        }

        if device.mode.isNativeEthernet {
            renewDHCP(interfaceName: device.bsdName)
            return
        }

        guard device.mode == .rndis else {
            openPhoneTetheringSettings()
            return
        }

        manuallyStoppedLocationIDs.remove(device.locationID)
        startRNDISViaHelper(locationID: device.locationID)
    }

    func stopTethering(markManual: Bool = true) {
        if markManual {
            if let activeID = helperStatus?.activeLocationID, activeID != 0 {
                manuallyStoppedLocationIDs.insert(activeID)
            }
            for dev in devices where dev.mode == .rndis {
                manuallyStoppedLocationIDs.insert(dev.locationID)
            }
        }

        if adbProxyRunning {
            stopADBProxy()
        }

        guard accessState == .enabled, let proxy = makeProxy() else {
            helperStatus = nil
            reconcileDerivedState(nativeDevice: devices.first(where: { $0.mode.isNativeEthernet && !$0.bsdName.isEmpty }),
                                  nativeStats: nil,
                                  nativeDHCP: nil,
                                  globalState: USBTetheringInspector.globalNetworkState())
            return
        }

        isWorking = true
        let token = UUID()
        actionXPCToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self, self.actionXPCToken == token else { return }
            self.actionXPCToken = nil
            self.isWorking = false
            self.handleXPCFailure()
        }

        proxy.stopUSBTethering { [weak self] data in
            Task { @MainActor in
                guard let self, self.actionXPCToken == token else { return }
                self.actionXPCToken = nil
                self.isWorking = false
                if let decoded = USBTetheringPolicy.decode(USBTetheringActionResult.self, from: data) {
                    self.helperError = false
                    self.helperStatus = decoded.status
                    self.lastTrafficSample = nil
                    self.downloadBytesPerSec = 0
                    self.uploadBytesPerSec = 0
                }
                self.refreshNow()
            }
        }
    }

    func renewDHCP(interfaceName: String? = nil) {
        lastError = nil
        refreshAccessState()
        guard accessState == .enabled else {
            authorize()
            return
        }

        let targetIf = interfaceName ?? activeInterfaceName
        guard USBTetheringPolicy.isValidBSDNetworkInterfaceName(targetIf),
              let proxy = makeProxy() else {
            lastError = "No active USB Ethernet interface found"
            return
        }

        isWorking = true
        let token = UUID()
        actionXPCToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 15.0) { [weak self] in
            guard let self, self.actionXPCToken == token else { return }
            self.actionXPCToken = nil
            self.isWorking = false
            self.handleXPCFailure()
        }

        let req = USBTetheringRenewRequest(interfaceName: targetIf, preferUSBRoute: preferUSBRoute)
        proxy.renewUSBTetheringDHCP(USBTetheringPolicy.encode(req)) { [weak self] data in
            Task { @MainActor in
                guard let self, self.actionXPCToken == token else { return }
                self.actionXPCToken = nil
                self.isWorking = false
                guard let decoded = USBTetheringPolicy.decode(USBTetheringActionResult.self, from: data) else {
                    self.handleXPCFailure()
                    return
                }
                self.helperError = false
                self.helperStatus = decoded.status
                self.lastError = decoded.error
                self.refreshNow()
            }
        }
    }

    func openPhoneTetheringSettings() {
        lastError = nil
        var triggeredViaLink = false
        if AndroidLinkService.shared.isConnected {
            AndroidLinkService.shared.sendTetherControl(action: "open_tether_settings")
            triggeredViaLink = true
            statusBanner = FeatureStrings.usbTethering(L10n.shared.language).openedSettingsViaLink
        }

        let serial = authorizedADBSerial
        let currentADB = adbPath ?? AndroidLinkSupport.adbExecutablePath()
        if let currentADB, let serial {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let firstTry = Shell.run(currentADB, [
                    "-s", serial, "shell", "am", "start",
                    "-n", "com.android.settings/.TetherSettings",
                ])
                var ok = firstTry.status == 0 && !firstTry.output.contains("Error")
                if !ok {
                    let secondTry = Shell.run(currentADB, [
                        "-s", serial, "shell", "am", "start",
                        "-a", "android.settings.TETHER_SETTINGS",
                    ])
                    ok = secondTry.status == 0 && !secondTry.output.contains("Error")
                }
                if !ok {
                    let thirdTry = Shell.run(currentADB, [
                        "-s", serial, "shell", "am", "start",
                        "-a", "android.settings.WIRELESS_SETTINGS",
                    ])
                    ok = thirdTry.status == 0
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if ok {
                        self.statusBanner = FeatureStrings.usbTethering(L10n.shared.language).openedSettingsViaADB
                    } else if !triggeredViaLink {
                        self.lastError = FeatureStrings.usbTethering(L10n.shared.language).openSettingsFailed
                    }
                }
            }
        } else if !triggeredViaLink {
            lastError = FeatureStrings.usbTethering(L10n.shared.language).connectADBOrLinkHint
        }
    }

    func startADBProxy() {
        lastError = nil
        statusBanner = nil

        if AndroidLinkService.shared.isConnected {
            AndroidLinkService.shared.sendTetherControl(action: "start_adb_proxy")
        }

        let port = USBTetheringPolicy.adbProxyPort
        let serial = authorizedADBSerial
        let resolvedADB = adbPath ?? AndroidLinkSupport.adbExecutablePath()

        guard let resolvedADB, let serial else {
            lastError = FeatureStrings.usbTethering(L10n.shared.language).adbRequiredError
            return
        }

        isWorking = true
        let applySysProxy = adbSystemProxy
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Ensure Vorssaint Android's UsbTetherProxyService is running if installed.
            _ = Shell.run(resolvedADB, [
                "-s", serial, "shell", "am", "start",
                "-W",
                "-n", "com.maclink.android/.MainActivity",
                "--es", "extra_tether_action", "start_adb_proxy",
            ])

            let forwardRes = Shell.run(resolvedADB, [
                "-s", serial, "forward", "tcp:\(port)", "tcp:\(port)",
            ])

            guard forwardRes.status == 0 else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isWorking = false
                    self.lastError = forwardRes.output.isEmpty ? "ADB forward failed" : forwardRes.output
                }
                return
            }

            // Brief delay for Android service socket bind before verifying local loopback port.
            Thread.sleep(forTimeInterval: 0.45)
            let reachable = Self.probeLoopbackPort(port: port)

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isWorking = false
                self.adbProxyRunning = true
                self.adbProxySerial = serial
                if applySysProxy {
                    if self.accessState == .enabled {
                        self.applyHelperLocalProxy(enable: true)
                    } else {
                        self.statusBanner = FeatureStrings.usbTethering(L10n.shared.language).adbProxyManualPortHint
                    }
                }
                if !reachable {
                    self.lastError = FeatureStrings.usbTethering(L10n.shared.language).adbProxyStartAppHint
                }
                self.reconcileDerivedState(
                    nativeDevice: self.devices.first(where: { $0.mode.isNativeEthernet && !$0.bsdName.isEmpty }),
                    nativeStats: nil,
                    nativeDHCP: nil,
                    globalState: USBTetheringInspector.globalNetworkState()
                )
                self.updatePollTimerNeed()
            }
        }
    }

    func stopADBProxy() {
        let port = USBTetheringPolicy.adbProxyPort
        let serial = adbProxySerial ?? authorizedADBSerial
        let resolvedADB = adbPath ?? AndroidLinkSupport.adbExecutablePath()

        if AndroidLinkService.shared.isConnected {
            AndroidLinkService.shared.sendTetherControl(action: "stop_adb_proxy")
        }

        adbProxyRunning = false
        adbProxySerial = nil

        if adbProxySystemApplied || helperStatus?.adbSystemProxyApplied == true {
            applyHelperLocalProxy(enable: false)
        }

        if let resolvedADB {
            DispatchQueue.global(qos: .utility).async {
                if let serial {
                    _ = Shell.run(resolvedADB, [
                        "-s", serial, "forward", "--remove", "tcp:\(port)",
                    ])
                } else {
                    _ = Shell.run(resolvedADB, ["forward", "--remove", "tcp:\(port)"])
                }
            }
        }

        reconcileDerivedState(
            nativeDevice: devices.first(where: { $0.mode.isNativeEthernet && !$0.bsdName.isEmpty }),
            nativeStats: nil,
            nativeDHCP: nil,
            globalState: USBTetheringInspector.globalNetworkState()
        )
    }

    // MARK: - Private Helper XPC

    private func startRNDISViaHelper(locationID: UInt64) {
        guard let proxy = makeProxy() else {
            helperError = true
            return
        }
        isWorking = true
        sessionState = .starting
        let token = UUID()
        actionXPCToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 15.0) { [weak self] in
            guard let self, self.actionXPCToken == token else { return }
            self.actionXPCToken = nil
            self.isWorking = false
            self.handleXPCFailure()
        }

        let req = USBTetheringStartRequest(locationID: locationID, preferUSBRoute: preferUSBRoute)
        proxy.startUSBTetheringRNDIS(USBTetheringPolicy.encode(req)) { [weak self] data in
            Task { @MainActor in
                guard let self, self.actionXPCToken == token else { return }
                self.actionXPCToken = nil
                self.isWorking = false
                guard let decoded = USBTetheringPolicy.decode(USBTetheringActionResult.self, from: data) else {
                    self.handleXPCFailure()
                    return
                }
                self.helperError = false
                self.helperStatus = decoded.status
                self.lastError = decoded.error
                if decoded.succeeded {
                    Self.log.notice("Started RNDIS USB tethering on location=\(locationID)")
                } else if let err = decoded.error {
                    Self.log.warning("RNDIS USB tethering failed: \(err, privacy: .public)")
                }
                self.refreshNow()
            }
        }
    }

    private func fetchHelperStatus(nativeDevice: USBTetheringDeviceInfo?,
                                   nativeStats: (rxBytes: UInt64, txBytes: UInt64, ipAddress: String?, isUp: Bool)?,
                                   nativeDHCP: USBTetheringDHCPInfo?,
                                   globalState: (primaryInterface: String?, defaultRouter: String?, dnsServers: [String])) {
        guard let proxy = makeProxy() else {
            reconcileDerivedState(nativeDevice: nativeDevice, nativeStats: nativeStats, nativeDHCP: nativeDHCP, globalState: globalState)
            return
        }

        let token = UUID()
        statusXPCToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, self.statusXPCToken == token else { return }
            self.statusXPCToken = nil
            self.handleXPCFailure()
            self.reconcileDerivedState(nativeDevice: nativeDevice, nativeStats: nativeStats, nativeDHCP: nativeDHCP, globalState: globalState)
        }

        proxy.usbTetheringStatus { [weak self] data in
            Task { @MainActor in
                guard let self, self.statusXPCToken == token else { return }
                self.statusXPCToken = nil
                if let decoded = USBTetheringPolicy.decode(USBTetheringActionResult.self, from: data) {
                    self.helperError = false
                    self.helperStatus = decoded.status
                    self.adbProxySystemApplied = decoded.status?.adbSystemProxyApplied ?? false
                }
                self.reconcileDerivedState(nativeDevice: nativeDevice, nativeStats: nativeStats, nativeDHCP: nativeDHCP, globalState: globalState)
                self.autoStartIfNeeded()
                self.updatePollTimerNeed()
            }
        }
    }

    private func applyHelperLocalProxy(enable: Bool) {
        guard accessState == .enabled, let proxy = makeProxy() else { return }
        let req = USBTetheringLocalProxyRequest(enable: enable, port: USBTetheringPolicy.adbProxyPort)
        proxy.setUSBTetheringLocalProxy(USBTetheringPolicy.encode(req)) { [weak self] data in
            Task { @MainActor in
                guard let self else { return }
                if let decoded = USBTetheringPolicy.decode(USBTetheringActionResult.self, from: data) {
                    self.helperError = false
                    self.helperStatus = decoded.status
                    self.adbProxySystemApplied = decoded.status?.adbSystemProxyApplied ?? enable
                    if !decoded.succeeded {
                        self.lastError = decoded.error
                    }
                }
            }
        }
    }

    private func reconcileDerivedState(nativeDevice: USBTetheringDeviceInfo?,
                                       nativeStats: (rxBytes: UInt64, txBytes: UInt64, ipAddress: String?, isUp: Bool)?,
                                       nativeDHCP: USBTetheringDHCPInfo?,
                                       globalState: (primaryInterface: String?, defaultRouter: String?, dnsServers: [String])) {
        if let hStatus = helperStatus,
           hStatus.connectionKind == .rndisBridge,
           hStatus.sessionState != .idle {
            connectionKind = .rndisBridge
            sessionState = hStatus.sessionState
            activeInterfaceName = hStatus.interfaceName
            activeDHCP = hStatus.dhcp
            defaultRouteOverUSB = hStatus.defaultRouteOverUSB
            updateTrafficCounters(interfaceName: hStatus.interfaceName, rx: hStatus.rxBytes, tx: hStatus.txBytes)
            if let err = hStatus.errorMessage, !err.isEmpty {
                lastError = err
            }
            return
        }

        if let nativeDevice, !nativeDevice.bsdName.isEmpty {
            connectionKind = nativeDevice.mode == .cdcNCM ? .nativeNCM : .nativeECM
            activeInterfaceName = nativeDevice.bsdName
            activeDHCP = nativeDHCP
            defaultRouteOverUSB = (globalState.primaryInterface == nativeDevice.bsdName)
            let stats = nativeStats ?? USBTetheringInspector.interfaceTrafficBytes(interfaceName: nativeDevice.bsdName)
            updateTrafficCounters(interfaceName: nativeDevice.bsdName, rx: stats.rxBytes, tx: stats.txBytes)
            if nativeDHCP?.ipAddress != nil || stats.ipAddress != nil {
                sessionState = .connected
            } else if stats.isUp {
                sessionState = .configuringDHCP
            } else {
                sessionState = .idle
            }
            return
        }

        if adbProxyRunning {
            connectionKind = .adbProxy
            sessionState = .connected
            activeInterfaceName = "127.0.0.1:\(USBTetheringPolicy.adbProxyPort)"
            activeDHCP = nil
            defaultRouteOverUSB = adbProxySystemApplied
            lastTrafficSample = nil
            rxBytes = 0
            txBytes = 0
            downloadBytesPerSec = 0
            uploadBytesPerSec = 0
            return
        }

        connectionKind = .none
        sessionState = .idle
        activeInterfaceName = ""
        activeDHCP = nil
        defaultRouteOverUSB = false
        lastTrafficSample = nil
        rxBytes = 0
        txBytes = 0
        downloadBytesPerSec = 0
        uploadBytesPerSec = 0
    }

    private func updateTrafficCounters(interfaceName: String, rx: UInt64, tx: UInt64) {
        rxBytes = rx
        txBytes = tx
        let now = Date()
        if let previous = lastTrafficSample, previous.iface == interfaceName {
            let dt = now.timeIntervalSince(previous.time)
            if dt >= 0.25 {
                let dRx = rx >= previous.rx ? Double(rx - previous.rx) : 0
                let dTx = tx >= previous.tx ? Double(tx - previous.tx) : 0
                downloadBytesPerSec = dRx / dt
                uploadBytesPerSec = dTx / dt
                lastTrafficSample = (interfaceName, rx, tx, now)
            }
        } else {
            lastTrafficSample = (interfaceName, rx, tx, now)
            downloadBytesPerSec = 0
            uploadBytesPerSec = 0
        }
    }

    private func autoStartIfNeeded() {
        guard AppFeature.usbTethering.isAvailable,
              isEnabled,
              autoStart,
              accessState == .enabled,
              !isWorking else {
            return
        }
        if let hState = helperStatus?.sessionState, hState == .connected || hState == .starting || hState == .configuringDHCP {
            return
        }
        guard let rndisDevice = devices.first(where: { $0.mode == .rndis }) else { return }
        guard !manuallyStoppedLocationIDs.contains(rndisDevice.locationID),
              lastAutoStartedLocationID != rndisDevice.locationID else {
            return
        }
        lastAutoStartedLocationID = rndisDevice.locationID
        startRNDISViaHelper(locationID: rndisDevice.locationID)
    }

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

    private func handleXPCFailure() {
        actionXPCToken = nil
        statusXPCToken = nil
        isWorking = false
        connection?.invalidate()
        connection = nil
        let current = Self.helperVersion
        let registered = UserDefaults.standard.string(forKey: DefaultsKey.fanControlHelperVersion)
        Self.log.warning("USB tethering XPC failed (registered=\(registered ?? "nil", privacy: .public), current=\(current, privacy: .public))")
        if accessState == .enabled {
            isWorking = true
            HelperRegistrationCoordinator.shared.recoverIfNeeded(allowWhenVersionMatches: true) { [weak self] ok in
                guard let self else { return }
                self.refreshAccessState()
                self.isWorking = false
                if ok {
                    self.helperError = false
                    self.refreshNow(forceADB: true)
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
                self.refreshNow(forceADB: true)
            } else {
                self.helperError = true
            }
        }
    }

    // MARK: - USB Hotplug & Timers

    private func ensureUSBNotificationsRunning() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshNow(forceADB: true)
                }
            }
        }

        guard usbNotifyPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        usbNotifyPort = port

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { ctx, iterator in
            while IOIteratorNext(iterator) != 0 {}
            guard let ctx else { return }
            let service = Unmanaged<USBTetheringService>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                service.handleUSBHotplugEvent()
            }
        }

        if let matchDict = IOServiceMatching("IOUSBDevice") {
            let kr = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matchDict, callback, refcon, &usbMatchedIterator)
            if kr == KERN_SUCCESS {
                while IOIteratorNext(usbMatchedIterator) != 0 {}
            }
        }
        if let termDict = IOServiceMatching("IOUSBDevice") {
            let kr = IOServiceAddMatchingNotification(port, kIOTerminatedNotification, termDict, callback, refcon, &usbTerminatedIterator)
            if kr == KERN_SUCCESS {
                while IOIteratorNext(usbTerminatedIterator) != 0 {}
            }
        }
    }

    private func handleUSBHotplugEvent() {
        refreshNow(forceADB: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshNow(forceADB: true)
        }
    }

    private func ensurePollTimerRunning() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshNow()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func updatePollTimerNeed() {
        let shouldPoll = uiSubscribers > 0
            || !devices.isEmpty
            || sessionState == .connected
            || sessionState == .starting
            || sessionState == .configuringDHCP
            || adbProxyRunning
        if shouldPoll {
            ensurePollTimerRunning()
        } else {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    private func stopAllObservers() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if usbMatchedIterator != 0 {
            IOObjectRelease(usbMatchedIterator)
            usbMatchedIterator = 0
        }
        if usbTerminatedIterator != 0 {
            IOObjectRelease(usbTerminatedIterator)
            usbTerminatedIterator = 0
        }
        if let port = usbNotifyPort {
            IONotificationPortDestroy(port)
            usbNotifyPort = nil
        }
    }

    private nonisolated static func probeLoopbackPort(port: UInt16) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                connect(sock, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }
}

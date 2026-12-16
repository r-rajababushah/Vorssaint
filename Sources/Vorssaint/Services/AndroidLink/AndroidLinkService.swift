// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Darwin
import Foundation
import Network
import SwiftUI
import UserNotifications

/// Runs local TCP/Bonjour servers, ADB USB forwarding, clipboard sync, notification mirror,
/// offline file transfer, screen streaming, and remote input for a paired Android phone.
@MainActor
final class AndroidLinkService: ObservableObject {
    static let shared = AndroidLinkService()

    // MARK: - Published State

    @Published private(set) var isListening = false
    @Published private(set) var connectionMode: AndroidLinkConnectionMode = .disconnected
    @Published private(set) var connectedDeviceName = ""
    @Published private(set) var phoneBatteryLevel: Int?
    @Published private(set) var isPhoneCharging = false
    @Published private(set) var pairingPin = AndroidLinkSupport.randomPin()
    @Published private(set) var localInterfaces: [AndroidLinkNetworkInfo.InterfaceAddress] = []
    @Published private(set) var adbPath: String?
    @Published private(set) var adbDevices: [AndroidADBDevice] = []
    @Published private(set) var adbStatusMessage: String?
    @Published private(set) var isUSBConnecting = false

    @Published private(set) var notifications: [AndroidPhoneNotification] = []
    @Published private(set) var transfers: [AndroidTransferItem] = []
    @Published private(set) var screenImage: NSImage?
    @Published private(set) var screenSize = CGSize(width: 1080, height: 2400)
    @Published private(set) var isScreenSharing = false
    @Published private(set) var mirrorFPS = 0
    @Published private(set) var statusMessage = ""
    @Published var isCapturingScreenshot = false

    var isConnected: Bool {
        connectionMode != .disconnected
    }

    var primaryInterface: AndroidLinkNetworkInfo.InterfaceAddress? {
        localInterfaces.first
    }

    func qrPayload(selectedAddress: String? = nil) -> String {
        let ips: [String]
        if let selectedAddress, !selectedAddress.isEmpty {
            let remaining = localInterfaces.map(\.address).filter { $0 != selectedAddress }
            ips = [selectedAddress] + remaining
        } else {
            ips = localInterfaces.map(\.address)
        }
        return AndroidLinkSupport.qrPayload(ips: ips, pin: pairingPin)
    }

    func downloadsDirectory() -> URL {
        let stored = UserDefaults.standard.string(forKey: DefaultsKey.androidLinkDownloadsFolder)
        let dir = AndroidLinkSupport.resolvedDownloadsDirectory(storedPath: stored)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Private Networking & Transfer State

    private let netQueue = DispatchQueue(label: "com.vorssaint.androidlink.net", qos: .userInitiated)
    private let decodeQueue = DispatchQueue(label: "com.vorssaint.androidlink.decode", qos: .userInitiated)

    private var controlListener: NWListener?
    private var screenListener: NWListener?
    private var controlConnection: NWConnection?
    private var screenConnection: NWConnection?
    private var pendingPeerIsLoopback = false

    private var controlBuffer = Data()
    private var screenBuffer = Data()

    private struct IncomingFileSession {
        let handle: FileHandle
        let url: URL
        let offer: AndroidFileOfferPayload
        var received: Int64
    }

    private var incomingFiles: [String: IncomingFileSession] = [:]

    private var clipboardTimer: Timer?
    private var lastPasteboardChangeCount = -1
    private var ignoredPasteboardChangeCount = -1
    private var lastSyncedClipboardText: String?

    private var fpsTimer: Timer?
    private var frameCounter = 0

    private init() {}

    // MARK: - Lifecycle & Configuration

    func startIfEnabled() {
        let enabled = UserDefaults.standard.object(forKey: DefaultsKey.androidLinkEnabled) as? Bool ?? true
        if enabled {
            start()
        } else {
            stop()
        }
    }

    func start() {
        refreshInterfaces()
        refreshADBStatus()
        guard controlListener == nil else {
            ensureTimersRunning()
            return
        }

        do {
            let controlParams = NWParameters.tcp
            controlParams.allowLocalEndpointReuse = true
            guard let controlPort = NWEndpoint.Port(rawValue: AndroidLinkSupport.controlPort),
                  let screenPort = NWEndpoint.Port(rawValue: AndroidLinkSupport.screenPort) else { return }

            let cListener = try NWListener(using: controlParams, on: controlPort)
            let hostName = Host.current().localizedName ?? "Mac"
            cListener.service = NWListener.Service(
                name: hostName,
                type: AndroidLinkSupport.bonjourServiceType
            )
            cListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.controlListener === cListener else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                    case .failed(let error):
                        self.isListening = false
                        self.statusMessage = error.localizedDescription
                    case .cancelled:
                        self.isListening = false
                    default:
                        break
                    }
                }
            }
            cListener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in
                    guard let self, self.controlListener === cListener else {
                        conn.cancel()
                        return
                    }
                    self.acceptControlConnection(conn)
                }
            }
            cListener.start(queue: netQueue)
            controlListener = cListener

            let screenParams = NWParameters.tcp
            screenParams.allowLocalEndpointReuse = true
            let sListener = try NWListener(using: screenParams, on: screenPort)
            sListener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in
                    guard let self, self.screenListener === sListener else {
                        conn.cancel()
                        return
                    }
                    self.acceptScreenConnection(conn)
                }
            }
            sListener.start(queue: netQueue)
            screenListener = sListener
            isListening = true
            ensureTimersRunning()
        } catch {
            isListening = false
            statusMessage = error.localizedDescription
        }
    }

    func stop() {
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        fpsTimer?.invalidate()
        fpsTimer = nil

        controlListener?.cancel()
        screenListener?.cancel()
        controlListener = nil
        screenListener = nil

        disconnectClient(keepListening: false)
        isListening = false
    }

    func disconnectClient(keepListening: Bool = true) {
        controlConnection?.cancel()
        screenConnection?.cancel()
        controlConnection = nil
        screenConnection = nil
        controlBuffer.removeAll(keepingCapacity: false)
        screenBuffer.removeAll(keepingCapacity: false)
        closePendingIncomingFiles(markFailed: true)
        connectionMode = .disconnected
        connectedDeviceName = ""
        phoneBatteryLevel = nil
        isPhoneCharging = false
        isScreenSharing = false
        mirrorFPS = 0
        screenImage = nil
        if !keepListening {
            isListening = false
        }
    }

    func regeneratePin() {
        pairingPin = AndroidLinkSupport.randomPin()
    }

    func refreshInterfaces() {
        localInterfaces = AndroidLinkNetworkInfo.localIPv4Addresses()
    }

    func refreshADBStatus() {
        AndroidADBBridge.refreshStatus { [weak self] path, devices in
            guard let self else { return }
            self.adbPath = path
            self.adbDevices = devices
            if path == nil {
                self.adbStatusMessage = nil
            }
        }
    }

    func connectUSB() {
        guard !isUSBConnecting else { return }
        if !isListening {
            start()
        }
        isUSBConnecting = true
        adbStatusMessage = nil
        AndroidADBBridge.setupUSBReverse { [weak self] result in
            guard let self else { return }
            self.isUSBConnecting = false
            self.adbPath = result.adbPath
            self.adbDevices = result.devices
            self.adbStatusMessage = result.errorMessage ?? result.connectedSerial
        }
    }

    // MARK: - Timers & Clipboard

    private func ensureTimersRunning() {
        if clipboardTimer == nil {
            let timer = Timer(timeInterval: 0.9, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.pollLocalPasteboard()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            clipboardTimer = timer
        }
        if fpsTimer == nil {
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.mirrorFPS = self.isScreenSharing ? self.frameCounter : 0
                    self.frameCounter = 0
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            fpsTimer = timer
        }
    }

    private func pollLocalPasteboard() {
        guard isConnected,
              UserDefaults.standard.object(forKey: DefaultsKey.androidLinkClipboardSync) as? Bool ?? true else {
            return
        }
        GeneralPasteboardAccess.shared.async(timeout: 0.4) { isExpired -> (Int, String?)? in
            guard !isExpired() else { return nil }
            let pasteboard = NSPasteboard.general
            let currentCount = pasteboard.changeCount
            let text = pasteboard.string(forType: .string)
            return (currentCount, text)
        } then: { [weak self] snapshot in
            guard let self, let snapshot else { return }
            self.handlePolledPasteboard(changeCount: snapshot.0, text: snapshot.1)
        }
    }

    private func handlePolledPasteboard(changeCount: Int, text: String?) {
        if lastPasteboardChangeCount == -1 {
            lastPasteboardChangeCount = changeCount
            return
        }
        guard changeCount != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = changeCount
        guard changeCount != ignoredPasteboardChangeCount else { return }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard text != lastSyncedClipboardText else { return }

        lastSyncedClipboardText = text
        sendClipboard(text: text)
    }

    func sendCurrentClipboard() {
        guard isConnected else { return }
        GeneralPasteboardAccess.shared.async(timeout: 0.4) { isExpired -> String? in
            guard !isExpired() else { return nil }
            return NSPasteboard.general.string(forType: .string)
        } then: { [weak self] text in
            guard let self, let text, !text.isEmpty else { return }
            self.lastSyncedClipboardText = text
            self.sendClipboard(text: text)
        }
    }

    private func sendClipboard(text: String) {
        let payload = AndroidClipboardSyncPayload(
            text: text,
            timestamp: Int64(Date().timeIntervalSince1970 * 1000)
        )
        sendJSON(payload, type: .clipboardSync)
    }

    // MARK: - Socket Connections

    private func acceptControlConnection(_ conn: NWConnection) {
        controlConnection?.cancel()
        controlBuffer.removeAll(keepingCapacity: false)
        closePendingIncomingFiles(markFailed: true)
        controlConnection = conn

        let endpointText = "\(conn.endpoint)"
        pendingPeerIsLoopback = AndroidLinkSupport.isLoopbackHost(endpointText)

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.controlConnection === conn else { return }
                switch state {
                case .ready:
                    self.receiveControlLoop(conn)
                case .failed, .cancelled:
                    self.disconnectClient()
                default:
                    break
                }
            }
        }
        conn.start(queue: netQueue)
    }

    private func acceptScreenConnection(_ conn: NWConnection) {
        screenConnection?.cancel()
        screenBuffer.removeAll(keepingCapacity: false)
        screenConnection = conn

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.screenConnection === conn else { return }
                switch state {
                case .ready:
                    self.receiveScreenLoop(conn)
                case .failed, .cancelled:
                    self.isScreenSharing = false
                    self.mirrorFPS = 0
                default:
                    break
                }
            }
        }
        conn.start(queue: netQueue)
    }

    private func receiveControlLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.controlConnection === conn else { return }
                if let data, !data.isEmpty {
                    self.controlBuffer.append(data)
                    let result = AndroidLinkCodec.extractFrames(from: &self.controlBuffer)
                    for frame in result.frames {
                        self.handlePacket(frame)
                    }
                    if result.oversized {
                        self.disconnectClient()
                        return
                    }
                }
                if isComplete || error != nil {
                    self.disconnectClient()
                    return
                }
                self.receiveControlLoop(conn)
            }
        }
    }

    private func receiveScreenLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 131_072) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.screenConnection === conn else { return }
                if let data, !data.isEmpty {
                    self.screenBuffer.append(data)
                    let result = AndroidLinkCodec.extractFrames(from: &self.screenBuffer)
                    for frame in result.frames {
                        self.handlePacket(frame)
                    }
                    if result.oversized {
                        conn.cancel()
                        return
                    }
                }
                if isComplete || error != nil {
                    self.isScreenSharing = false
                    self.mirrorFPS = 0
                    return
                }
                self.receiveScreenLoop(conn)
            }
        }
    }

    // MARK: - Packet Handling

    private func handlePacket(_ frame: AndroidLinkFrame) {
        switch frame.type {
        case .hello:
            guard let hello = AndroidLinkCodec.decodeJSON(AndroidHelloPayload.self, from: frame.payload) else { return }
            let requirePin = UserDefaults.standard.bool(forKey: DefaultsKey.androidLinkRequirePin)
            let allowed = AndroidLinkSupport.pinMatches(
                expected: pairingPin,
                provided: hello.pairingPin,
                requirePin: requirePin,
                isLoopback: pendingPeerIsLoopback
            )
            let macName = Host.current().localizedName ?? "Mac"
            guard allowed else {
                let reject = AndroidHelloAckPayload(
                    accepted: false,
                    deviceName: macName,
                    reason: "Invalid PIN",
                    protocolVersion: 1
                )
                if let data = AndroidLinkCodec.encodeJSON(reject, type: .helloAck), let conn = controlConnection {
                    conn.send(content: data, completion: .contentProcessed { [weak self] _ in
                        Task { @MainActor in
                            if self?.controlConnection === conn {
                                self?.disconnectClient()
                            }
                        }
                    })
                } else {
                    disconnectClient()
                }
                return
            }

            connectedDeviceName = hello.deviceName
            phoneBatteryLevel = hello.batteryLevel
            isPhoneCharging = hello.isCharging ?? false
            connectionMode = pendingPeerIsLoopback ? .usb : .wifi
            statusMessage = ""

            let ack = AndroidHelloAckPayload(
                accepted: true,
                deviceName: macName,
                reason: nil,
                protocolVersion: 1
            )
            sendJSON(ack, type: .helloAck)

        case .helloAck, .pong:
            break

        case .ping:
            sendRaw(AndroidLinkCodec.encodePacket(type: .pong))

        case .notificationPost:
            guard UserDefaults.standard.object(forKey: DefaultsKey.androidLinkNotificationsEnabled) as? Bool ?? true,
                  let notif = AndroidLinkCodec.decodeJSON(AndroidPhoneNotification.self, from: frame.payload) else { return }
            if let index = notifications.firstIndex(where: { $0.key == notif.key }) {
                notifications[index] = notif
            } else {
                notifications.insert(notif, at: 0)
                if notifications.count > 100 {
                    notifications.removeLast(notifications.count - 100)
                }
            }
            deliverIncomingNotification(notif)

        case .notificationRemove:
            guard let removed = AndroidLinkCodec.decodeJSON(AndroidNotificationRemovePayload.self, from: frame.payload) else { return }
            notifications.removeAll { $0.key == removed.key }
            AndroidNotificationPopupManager.shared.dismiss(matchingKey: removed.key)

        case .clipboardSync:
            guard UserDefaults.standard.object(forKey: DefaultsKey.androidLinkClipboardSync) as? Bool ?? true,
                  let payload = AndroidLinkCodec.decodeJSON(AndroidClipboardSyncPayload.self, from: frame.payload) else { return }
            guard AndroidLinkSupport.shouldSyncClipboard(
                incomingText: payload.text,
                lastRemoteText: lastSyncedClipboardText,
                lastLocalText: lastSyncedClipboardText
            ) else { return }
            lastSyncedClipboardText = payload.text
            let text = payload.text
            GeneralPasteboardAccess.shared.async(timeout: 0.6) { isExpired -> ClipboardHistoryWriteResult? in
                ClipboardHistoryWrite.text(text).write(to: NSPasteboard.general, isExpired: isExpired)
            } then: { [weak self] result in
                guard let self, let result, result.succeeded else { return }
                self.ignoredPasteboardChangeCount = result.changeCount
                self.lastPasteboardChangeCount = result.changeCount
            }

        case .fileOffer:
            guard let offer = AndroidLinkCodec.decodeJSON(AndroidFileOfferPayload.self, from: frame.payload) else { return }
            startReceivingFile(offer)

        case .fileChunk:
            guard let (transferId, chunk) = AndroidLinkCodec.decodeFileChunk(frame.payload) else { return }
            appendFileChunk(transferId: transferId, chunk: chunk)

        case .fileComplete:
            guard let complete = AndroidLinkCodec.decodeJSON(AndroidFileCompletePayload.self, from: frame.payload) else { return }
            finishReceivingFile(complete)

        case .screenFrame:
            guard let decoded = AndroidLinkCodec.decodeScreenFrame(frame.payload) else { return }
            decodeAndPublishScreenFrame(width: decoded.width, height: decoded.height, jpegData: decoded.jpegData)

        case .lockMac:
            if UserDefaults.standard.object(forKey: DefaultsKey.androidLinkAllowRemoteLock) as? Bool ?? true {
                lockMacScreen()
            }

        case .notificationReply, .notificationDismiss, .notificationAction,
             .screenControlCmd, .inputTouch, .inputNav, .inputText, .tetherControl:
            break
        }
    }

    // MARK: - Outgoing Control Commands

    private func sendJSON<T: Encodable>(_ value: T, type: AndroidLinkPacketType) {
        guard let data = AndroidLinkCodec.encodeJSON(value, type: type) else { return }
        sendRaw(data)
    }

    private func sendRaw(_ data: Data) {
        guard let conn = controlConnection else { return }
        conn.send(content: data, completion: .contentProcessed { _ in })
    }

    func replyToNotification(key: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isConnected else { return }
        sendJSON(AndroidNotificationReplyPayload(key: key, replyText: trimmed), type: .notificationReply)
    }

    func triggerNotificationAction(key: String, actionIndex: Int) {
        guard isConnected else { return }
        sendJSON(AndroidNotificationActionPayload(key: key, actionIndex: actionIndex), type: .notificationAction)
    }

    func dismissNotification(key: String) {
        notifications.removeAll { $0.key == key }
        AndroidNotificationPopupManager.shared.dismiss(matchingKey: key)
        if isConnected {
            sendJSON(AndroidNotificationDismissPayload(key: key), type: .notificationDismiss)
        }
    }

    func clearAllNotifications() {
        let keys = notifications.map(\.key)
        notifications.removeAll()
        AndroidNotificationPopupManager.shared.dismiss(matchingKey: nil)
        guard isConnected else { return }
        for key in keys {
            sendJSON(AndroidNotificationDismissPayload(key: key), type: .notificationDismiss)
        }
    }

    func requestScreenStart(quality: Int? = nil) {
        guard isConnected else { return }
        let stored = UserDefaults.standard.integer(forKey: DefaultsKey.androidLinkMirrorQuality)
        let targetQuality = AndroidLinkSupport.sanitizedMirrorQuality(quality ?? stored)
        sendJSON(
            AndroidScreenControlPayload(command: "START", quality: targetQuality),
            type: .screenControlCmd
        )
    }

    func requestScreenStop() {
        isScreenSharing = false
        mirrorFPS = 0
        guard isConnected else { return }
        sendJSON(
            AndroidScreenControlPayload(command: "STOP", quality: nil),
            type: .screenControlCmd
        )
    }

    func updateMirrorQuality(_ quality: Int) {
        let sanitized = AndroidLinkSupport.sanitizedMirrorQuality(quality)
        UserDefaults.standard.set(sanitized, forKey: DefaultsKey.androidLinkMirrorQuality)
        guard isConnected, isScreenSharing else { return }
        sendJSON(
            AndroidScreenControlPayload(command: "QUALITY", quality: sanitized),
            type: .screenControlCmd
        )
    }

    func sendTouch(action: String, normalizedPoint: CGPoint) {
        guard isConnected else { return }
        let payload = AndroidInputTouchPayload(
            action: action,
            x: min(1.0, max(0.0, Double(normalizedPoint.x))),
            y: min(1.0, max(0.0, Double(normalizedPoint.y)))
        )
        sendJSON(payload, type: .inputTouch)
    }

    func sendNav(_ action: String) {
        guard isConnected else { return }
        sendJSON(AndroidInputNavPayload(action: action), type: .inputNav)
    }

    func sendInputText(_ text: String) {
        guard isConnected, !text.isEmpty else { return }
        sendJSON(AndroidInputTextPayload(text: text), type: .inputText)
    }

    func sendTetherControl(action: String) {
        guard isConnected, !action.isEmpty else { return }
        sendJSON(AndroidTetherControlPayload(action: action), type: .tetherControl)
    }

    // MARK: - Notifications

    private func deliverIncomingNotification(_ notif: AndroidPhoneNotification) {
        let floatingEnabled = UserDefaults.standard.object(forKey: DefaultsKey.androidLinkNotificationPopupEnabled) as? Bool ?? true
        let hasExtraActions = (notif.actions ?? []).contains { !$0.isReply }
        if floatingEnabled || hasExtraActions || Bundle.main.bundleIdentifier == nil {
            AndroidNotificationPopupManager.shared.show(notif, service: self)
            return
        }

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                if settings.authorizationStatus == .authorized {
                    let strings = FeatureStrings.androidLink(L10n.shared.language)
                    Notifier.postPhoneNotification(
                        key: notif.key,
                        title: notif.appName,
                        subtitle: notif.title,
                        body: notif.text,
                        canReply: notif.canReply,
                        replyLabel: strings.replyButton,
                        replyPlaceholder: strings.replyPlaceholder,
                        dismissLabel: strings.dismissButton
                    )
                } else {
                    AndroidNotificationPopupManager.shared.show(notif, service: self)
                }
            }
        }
    }

    // MARK: - Screen Decoding

    private func decodeAndPublishScreenFrame(width: Int, height: Int, jpegData: Data) {
        decodeQueue.async { [weak self] in
            guard let image = NSImage(data: jpegData) else { return }
            DispatchQueue.main.async {
                guard let self, self.isConnected else { return }
                self.screenSize = CGSize(width: width, height: height)
                self.screenImage = image
                self.isScreenSharing = true
                self.frameCounter += 1
            }
        }
    }

    // MARK: - File Transfers & Interactive Screenshot

    func sendFiles(urls: [URL]) {
        guard isConnected else { return }
        for url in urls {
            Task {
                await sendSingleFile(url: url, deleteAfterSend: false)
            }
        }
    }

    func captureAndSendScreenshot() {
        guard isConnected, !isCapturingScreenshot else { return }
        isCapturingScreenshot = true
        let tempName = "Vorssaint-Screenshot-\(Int(Date().timeIntervalSince1970)).png"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(tempName)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-x", tempURL.path]
            try? process.run()
            process.waitUntilExit()
            let captured = process.terminationStatus == 0 && FileManager.default.fileExists(atPath: tempURL.path)

            DispatchQueue.main.async {
                guard let self else { return }
                self.isCapturingScreenshot = false
                guard captured else {
                    try? FileManager.default.removeItem(at: tempURL)
                    return
                }
                Task {
                    await self.sendSingleFile(url: tempURL, deleteAfterSend: true)
                }
            }
        }
    }

    private func startReceivingFile(_ offer: AndroidFileOfferPayload) {
        let dir = downloadsDirectory()
        let dest = AndroidLinkSupport.uniqueDestinationURL(in: dir, fileName: offer.fileName)
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: dest) else { return }

        incomingFiles[offer.transferId] = IncomingFileSession(
            handle: handle,
            url: dest,
            offer: offer,
            received: 0
        )
        transfers.insert(
            AndroidTransferItem(
                id: offer.transferId,
                fileName: dest.lastPathComponent,
                totalBytes: offer.fileSize,
                transferredBytes: 0,
                direction: .incoming,
                state: .active,
                localURL: dest
            ),
            at: 0
        )
    }

    private func appendFileChunk(transferId: String, chunk: Data) {
        guard var session = incomingFiles[transferId] else { return }
        do {
            try session.handle.write(contentsOf: chunk)
            session.received += Int64(chunk.count)
            incomingFiles[transferId] = session
            if let idx = transfers.firstIndex(where: { $0.id == transferId }) {
                transfers[idx].transferredBytes = session.received
            }
        } catch {
            try? session.handle.close()
            incomingFiles.removeValue(forKey: transferId)
            if let idx = transfers.firstIndex(where: { $0.id == transferId }) {
                transfers[idx].state = .failed
            }
        }
    }

    private func finishReceivingFile(_ complete: AndroidFileCompletePayload) {
        guard let session = incomingFiles.removeValue(forKey: complete.transferId) else { return }
        try? session.handle.close()
        if let idx = transfers.firstIndex(where: { $0.id == complete.transferId }) {
            transfers[idx].transferredBytes = session.offer.fileSize
            transfers[idx].state = .completed
        }
        let strings = FeatureStrings.androidLink(L10n.shared.language)
        if Bundle.main.bundleIdentifier != nil {
            Notifier.post(title: strings.title, body: session.url.lastPathComponent)
        }
    }

    private func closePendingIncomingFiles(markFailed: Bool) {
        for (id, session) in incomingFiles {
            try? session.handle.close()
            if markFailed, let idx = transfers.firstIndex(where: { $0.id == id }) {
                transfers[idx].state = .failed
            }
        }
        incomingFiles.removeAll()
    }

    private func sendSingleFile(url: URL, deleteAfterSend: Bool) async {
        defer {
            if deleteAfterSend {
                try? FileManager.default.removeItem(at: url)
            }
        }

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int64,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return
        }
        defer { try? handle.close() }

        let transferId = UUID().uuidString
        let fileName = AndroidLinkSupport.sanitizedFileName(url.lastPathComponent)
        let offer = AndroidFileOfferPayload(
            transferId: transferId,
            fileName: fileName,
            fileSize: fileSize,
            mimeType: "application/octet-stream"
        )
        transfers.insert(
            AndroidTransferItem(
                id: transferId,
                fileName: fileName,
                totalBytes: fileSize,
                transferredBytes: 0,
                direction: .outgoing,
                state: .active,
                localURL: deleteAfterSend ? nil : url
            ),
            at: 0
        )
        sendJSON(offer, type: .fileOffer)

        var sent: Int64 = 0
        var sendFailed = false
        while true {
            guard controlConnection != nil, isConnected else {
                sendFailed = true
                break
            }
            let chunk = (try? handle.read(upToCount: AndroidLinkSupport.fileChunkSize)) ?? Data()
            if chunk.isEmpty { break }
            guard let packet = AndroidLinkCodec.encodeFileChunk(transferId: transferId, chunk: chunk) else {
                sendFailed = true
                break
            }
            let ok = await sendAsyncPacket(packet)
            if !ok {
                sendFailed = true
                break
            }
            sent += Int64(chunk.count)
            if let idx = transfers.firstIndex(where: { $0.id == transferId }) {
                transfers[idx].transferredBytes = sent
            }
        }

        if sendFailed {
            if let idx = transfers.firstIndex(where: { $0.id == transferId }) {
                transfers[idx].state = .failed
            }
            return
        }

        sendJSON(
            AndroidFileCompletePayload(transferId: transferId, fileName: fileName, fileSize: fileSize),
            type: .fileComplete
        )
        if let idx = transfers.firstIndex(where: { $0.id == transferId }) {
            transfers[idx].transferredBytes = fileSize
            transfers[idx].state = .completed
        }
    }

    private func sendAsyncPacket(_ packet: Data) async -> Bool {
        guard let conn = controlConnection else { return false }
        return await withCheckedContinuation { continuation in
            conn.send(content: packet, completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    func revealTransfer(_ item: AndroidTransferItem) {
        if let url = item.localURL, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(downloadsDirectory())
        }
    }

    // MARK: - Remote Lock Mac

    private func lockMacScreen() {
        typealias SACLockScreenImmediateFn = @convention(c) () -> Void
        let path = "/System/Library/PrivateFrameworks/login.framework/login"
        if let handle = dlopen(path, RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            let lockFn = unsafeBitCast(sym, to: SACLockScreenImmediateFn.self)
            lockFn()
            dlclose(handle)
            return
        }
        let saverURL = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        NSWorkspace.shared.openApplication(at: saverURL, configuration: NSWorkspace.OpenConfiguration())
    }
}

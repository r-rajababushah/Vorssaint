// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AndroidLinkWindowController: NSObject, NSWindowDelegate {
    static let shared = AndroidLinkWindowController()

    enum WorkspaceTab: Int, CaseIterable, Hashable {
        case mirror
        case notifications
        case files
        case pair
    }

    private var window: NSWindow?
    private let state = AndroidLinkWorkspaceState()

    private override init() {
        super.init()
    }

    func show(initialTab: WorkspaceTab? = nil) {
        if let initialTab {
            state.selectedTab = initialTab
        }
        AndroidLinkService.shared.startIfEnabled()
        AndroidLinkService.shared.refreshInterfaces()
        AndroidLinkService.shared.refreshADBStatus()

        if let existing = window {
            existing.title = FeatureStrings.androidLink(L10n.shared.language).title
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = AndroidLinkWorkspaceView(workspaceState: state)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = FeatureStrings.androidLink(L10n.shared.language).title
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.setContentSize(NSSize(width: 780, height: 580))
        win.minSize = NSSize(width: 660, height: 480)
        win.titlebarAppearsTransparent = false
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

@MainActor
private final class AndroidLinkWorkspaceState: ObservableObject {
    @Published var selectedTab: AndroidLinkWindowController.WorkspaceTab = .mirror
}

private struct AndroidLinkWorkspaceView: View {
    @ObservedObject var workspaceState: AndroidLinkWorkspaceState
    @ObservedObject private var service = AndroidLinkService.shared
    @ObservedObject private var l10n = L10n.shared

    @AppStorage(DefaultsKey.androidLinkMirrorQuality)
    private var mirrorQuality = AndroidLinkSupport.defaultMirrorQuality
    @AppStorage(DefaultsKey.androidLinkRequirePin)
    private var requirePin = false

    @State private var selectedInterfaceAddress: String = ""
    @State private var remoteText: String = ""
    @State private var replyDrafts: [String: String] = [:]
    @State private var isDropTargeted = false

    private var strings: AndroidLinkFeatureStrings {
        FeatureStrings.androidLink(l10n.language)
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeader
            Divider()
            tabContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            syncSelectedInterface()
            service.refreshInterfaces()
            service.refreshADBStatus()
        }
        .onChange(of: service.localInterfaces) { _, _ in
            syncSelectedInterface()
        }
    }

    private func syncSelectedInterface() {
        let valid = service.localInterfaces.map(\.address)
        if !valid.contains(selectedInterfaceAddress) {
            selectedInterfaceAddress = valid.first ?? ""
        }
    }

    // MARK: - Header & Status

    private var topHeader: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(connectionSummary)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    if service.isConnected {
                        HStack(spacing: 6) {
                            Text(service.connectionMode == .usb ? strings.connectedUSB : strings.connectedWiFi)
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                            if let battery = service.phoneBatteryLevel {
                                HStack(spacing: 2) {
                                    Image(systemName: service.isPhoneCharging ? "battery.100.bolt" : "battery.75")
                                    Text("\(battery)%")
                                }
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            }
                        }
                    } else if let adbMessage = service.adbStatusMessage,
                              !adbMessage.isEmpty,
                              adbMessage != "missing_adb",
                              adbMessage != "no_device" {
                        Text(String(format: strings.usbStatusConnectedFormat, adbMessage))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 8)

            Picker("", selection: $workspaceState.selectedTab) {
                Text(strings.mirrorTab).tag(AndroidLinkWindowController.WorkspaceTab.mirror)
                Text(notificationsTabLabel).tag(AndroidLinkWindowController.WorkspaceTab.notifications)
                Text(strings.filesTab).tag(AndroidLinkWindowController.WorkspaceTab.files)
                Text(strings.pairTab).tag(AndroidLinkWindowController.WorkspaceTab.pair)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 340)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if service.isConnected {
                    Button(strings.disconnectButton) {
                        service.disconnectClient()
                    }
                    .controlSize(.small)
                } else {
                    Button {
                        service.connectUSB()
                    } label: {
                        if service.isUSBConnecting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(strings.connectUSB, systemImage: "cable.connector")
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(service.isUSBConnecting)
                }

                Button {
                    SettingsRouter.shared.page = .androidLink
                    appDelegate()?.openSettingsWindow()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l10n.s.menuSettings)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var notificationsTabLabel: String {
        service.notifications.isEmpty
            ? strings.notificationsTab
            : "\(strings.notificationsTab) (\(service.notifications.count))"
    }

    private var statusColor: Color {
        if service.isConnected { return .green }
        if service.isListening { return .orange }
        return .secondary
    }

    private var connectionSummary: String {
        if service.isConnected {
            return String(format: strings.connectedFormat, service.connectedDeviceName)
        }
        return service.isListening ? strings.listening : strings.disconnected
    }

    @ViewBuilder
    private var tabContent: some View {
        switch workspaceState.selectedTab {
        case .mirror:
            mirrorTab
        case .notifications:
            notificationsTab
        case .files:
            filesTab
        case .pair:
            pairTab
        }
    }

    // MARK: - Mirror Tab

    private var mirrorTab: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(0.85))
                if let img = service.screenImage {
                    GeometryReader { geo in
                        ZStack {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: geo.size.width, height: geo.size.height)
                            AndroidMirrorInputOverlay(
                                viewportSize: geo.size,
                                imageSize: service.screenSize,
                                onTouch: { action, point in
                                    service.sendTouch(action: action, normalizedPoint: point)
                                }
                            )
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(6)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "iphone.gen3")
                            .font(.system(size: 38))
                            .foregroundStyle(.secondary)
                        Text(strings.mirrorPlaceholder)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            if service.isConnected {
                                Button(strings.startMirror) {
                                    service.requestScreenStart(quality: mirrorQuality)
                                }
                                .buttonStyle(.borderedProminent)
                            } else {
                                Button(strings.pairTab) {
                                    workspaceState.selectedTab = .pair
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                    .padding(24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button(service.isScreenSharing ? strings.stopMirror : strings.startMirror) {
                            if service.isScreenSharing {
                                service.requestScreenStop()
                            } else {
                                service.requestScreenStart(quality: mirrorQuality)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!service.isConnected)

                        Spacer()

                        if service.isScreenSharing {
                            Text(String(format: strings.fpsFormat, service.mirrorFPS))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(strings.mirrorHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(strings.mirrorQualityLabel)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(AndroidLinkSupport.sanitizedMirrorQuality(mirrorQuality))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(AndroidLinkSupport.sanitizedMirrorQuality(mirrorQuality)) },
                            set: { newValue in
                                mirrorQuality = AndroidLinkSupport.sanitizedMirrorQuality(Int(newValue.rounded()))
                                service.updateMirrorQuality(mirrorQuality)
                            }
                        ),
                        in: Double(AndroidLinkSupport.minMirrorQuality)...Double(AndroidLinkSupport.maxMirrorQuality),
                        step: 5
                    )
                }
                .padding(12)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        navButton(strings.quickBack, symbol: "chevron.backward", action: "BACK")
                        navButton(strings.quickHome, symbol: "circle", action: "HOME")
                        navButton(strings.quickRecents, symbol: "square.stack", action: "RECENTS")
                        navButton(strings.quickNotifications, symbol: "bell", action: "NOTIFICATIONS")
                        navButton("Vol -", symbol: "speaker.wave.1", action: "VOL_DOWN")
                        navButton("Vol +", symbol: "speaker.wave.3", action: "VOL_UP")
                    }
                    navButton(strings.quickLockPhone, symbol: "lock", action: "LOCK")
                }
                .padding(12)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        TextField(strings.remoteTextPlaceholder, text: $remoteText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { submitRemoteText() }
                        Button(strings.sendText) { submitRemoteText() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!service.isConnected || remoteText.isEmpty)
                    }

                    HStack(spacing: 6) {
                        Button {
                            service.captureAndSendScreenshot()
                        } label: {
                            Label(strings.sendScreenshot, systemImage: "camera.viewfinder")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(!service.isConnected || service.isCapturingScreenshot)

                        Button {
                            service.sendCurrentClipboard()
                        } label: {
                            Label(strings.sendClipboard, systemImage: "doc.on.clipboard")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(!service.isConnected)
                    }
                    .controlSize(.small)
                }
                .padding(12)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Spacer()
            }
            .frame(width: 270)
        }
        .padding(16)
    }

    private func navButton(_ title: String, symbol: String, action: String) -> some View {
        Button {
            service.sendNav(action)
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 11.5))
                .frame(maxWidth: .infinity)
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .disabled(!service.isConnected)
    }

    private func submitRemoteText() {
        let trimmed = remoteText
        guard !trimmed.isEmpty else { return }
        service.sendInputText(trimmed)
        remoteText = ""
    }

    // MARK: - Notifications Tab

    private var notificationsTab: some View {
        VStack(spacing: 12) {
            HStack {
                Text(strings.notificationsTab)
                    .font(.headline)
                Spacer()
                if !service.notifications.isEmpty {
                    Button(strings.clearAllButton) {
                        service.clearAllNotifications()
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            if service.notifications.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bell.slash")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text(strings.noNotifications)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(service.notifications) { notif in
                            notificationRow(notif)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func notificationRow(_ notif: AndroidPhoneNotification) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(notif.appName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(formattedTimestamp(notif.timestamp))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if !notif.title.isEmpty {
                        Text(notif.title)
                            .font(.subheadline.weight(.semibold))
                    }
                    if !notif.text.isEmpty {
                        Text(notif.text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Button(strings.dismissButton) {
                    service.dismissNotification(key: notif.key)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            let extraActions = (notif.actions ?? []).filter { !$0.isReply }
            if !extraActions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(extraActions) { action in
                        Button(action.title) {
                            service.triggerNotificationAction(key: notif.key, actionIndex: action.index)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .disabled(!service.isConnected)
                    }
                }
            }

            if notif.canReply {
                let draftBinding = Binding<String>(
                    get: { replyDrafts[notif.key] ?? "" },
                    set: { replyDrafts[notif.key] = $0 }
                )
                HStack(spacing: 6) {
                    TextField(strings.replyPlaceholder, text: draftBinding)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { sendNotificationReply(key: notif.key) }
                    Button(strings.replyButton) {
                        sendNotificationReply(key: notif.key)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        !service.isConnected
                            || (replyDrafts[notif.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func sendNotificationReply(key: String) {
        let draft = (replyDrafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        service.replyToNotification(key: key, text: draft)
        replyDrafts[key] = ""
    }

    private func formattedTimestamp(_ millis: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(millis) / 1000.0)
        return DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
    }

    // MARK: - Files Tab

    private var filesTab: some View {
        VStack(spacing: 14) {
            VStack(spacing: 10) {
                Image(systemName: "arrow.up.arrow.down.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
                Text(strings.dropFilesHint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button(strings.sendFiles) {
                        chooseAndSendFiles()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!service.isConnected)

                    Button(strings.sendScreenshot) {
                        service.captureAndSendScreenshot()
                    }
                    .disabled(!service.isConnected || service.isCapturingScreenshot)

                    Button(strings.sendClipboard) {
                        service.sendCurrentClipboard()
                    }
                    .disabled(!service.isConnected)

                    Button(strings.openFolder) {
                        NSWorkspace.shared.open(service.downloadsDirectory())
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(20)
            .background(.quaternary.opacity(isDropTargeted ? 0.55 : 0.35),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [6, 4])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDroppedFiles(providers)
            }

            if service.transfers.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(strings.noTransfers)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(service.transfers) { item in
                            transferRow(item)
                        }
                    }
                }
            }
        }
        .padding(16)
    }

    private func transferRow(_ item: AndroidTransferItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.direction == .incoming ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(item.state == .failed ? Color.red : Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if item.state == .active {
                        ProgressView(value: item.progress)
                            .frame(maxWidth: 180)
                    }
                }
            }

            Spacer()

            if item.localURL != nil {
                Button(strings.revealButton) {
                    service.revealTransfer(item)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func chooseAndSendFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            service.sendFiles(urls: panel.urls)
        }
    }

    private func handleDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                guard let fileURL = url, !fileURL.hasDirectoryPath else { return }
                Task { @MainActor in
                    AndroidLinkService.shared.sendFiles(urls: [fileURL])
                }
            }
        }
        return accepted
    }

    // MARK: - Pair Tab

    private var pairTab: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.qrCaption)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let qrImage = AndroidLinkNetworkInfo.qrImage(
                    for: service.qrPayload(selectedAddress: selectedInterfaceAddress),
                    size: 210
                ) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 196, height: 196)
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .frame(maxWidth: .infinity)
                }

                if !service.localInterfaces.isEmpty {
                    HStack(spacing: 8) {
                        Picker("", selection: $selectedInterfaceAddress) {
                            ForEach(service.localInterfaces) { iface in
                                Text("\(iface.kindLabel) (\(iface.address))").tag(iface.address)
                            }
                        }
                        .labelsHidden()
                        Button(strings.refreshIPs) {
                            service.refreshInterfaces()
                        }
                        .controlSize(.small)
                    }
                } else {
                    Button(strings.refreshIPs) {
                        service.refreshInterfaces()
                    }
                    .controlSize(.small)
                }

                HStack {
                    if requirePin {
                        Text(String(format: strings.pinFormat, service.pairingPin))
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    }
                    Spacer()
                    Button(strings.newPin) {
                        service.regeneratePin()
                    }
                    .controlSize(.small)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 12) {
                Label(strings.connectUSB, systemImage: "cable.connector")
                    .font(.headline)

                Text(adbSummaryText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !service.adbDevices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(service.adbDevices) { device in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(device.state == "device" ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(device.displayName)
                                    .font(.system(size: 12, design: .monospaced))
                                Spacer()
                                Text(device.state)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }

                if AppFeature.usbTethering.isAvailable {
                    USBTetheringWorkspaceQuickStrip()
                }

                Spacer()

                HStack(spacing: 8) {
                    Button(strings.connectUSB) {
                        service.connectUSB()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(service.isUSBConnecting)

                    Button(strings.refreshIPs) {
                        service.refreshADBStatus()
                    }
                    .controlSize(.regular)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(16)
    }

    private var adbSummaryText: String {
        if let msg = service.adbStatusMessage {
            if msg == "missing_adb" { return strings.usbStatusNoADB }
            if msg == "no_device" { return strings.usbStatusNoDevice }
            if !msg.isEmpty { return String(format: strings.usbStatusConnectedFormat, msg) }
        }
        if service.adbPath == nil { return strings.usbStatusNoADB }
        if service.adbDevices.contains(where: { $0.state == "device" }) {
            return strings.usbStatusReady
        }
        return strings.usbStatusNoDevice
    }
}

/// Captures flipped click, drag, and trackpad/wheel scroll inside the mirrored phone canvas.
private struct AndroidMirrorInputOverlay: NSViewRepresentable {
    let viewportSize: CGSize
    let imageSize: CGSize
    let onTouch: (String, CGPoint) -> Void

    func makeNSView(context: Context) -> MirrorCanvasNSView {
        let view = MirrorCanvasNSView()
        view.viewportSize = viewportSize
        view.imageSize = imageSize
        view.onTouch = onTouch
        return view
    }

    func updateNSView(_ nsView: MirrorCanvasNSView, context: Context) {
        nsView.viewportSize = viewportSize
        nsView.imageSize = imageSize
        nsView.onTouch = onTouch
    }
}

private final class MirrorCanvasNSView: NSView {
    var viewportSize: CGSize = .zero
    var imageSize: CGSize = .zero
    var onTouch: ((String, CGPoint) -> Void)?

    private var lastMoveTimestamp: TimeInterval = 0
    private var lastScrollTimestamp: TimeInterval = 0
    private var isDragging = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func normalizedPoint(for event: NSEvent) -> CGPoint? {
        let local = convert(event.locationInWindow, from: nil)
        return AndroidLinkSupport.normalizedTouchPoint(
            location: local,
            viewportSize: bounds.size,
            imageSize: imageSize
        )
    }

    override func mouseDown(with event: NSEvent) {
        guard let point = normalizedPoint(for: event) else { return }
        isDragging = true
        onTouch?("DOWN", point)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastMoveTimestamp >= 0.025 else { return }
        lastMoveTimestamp = now
        if let point = normalizedPoint(for: event) {
            onTouch?("MOVE", point)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        if let point = normalizedPoint(for: event) {
            onTouch?("UP", point)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastScrollTimestamp >= 0.14 else { return }
        let delta = event.scrollingDeltaY
        guard abs(delta) >= 1.5, let point = normalizedPoint(for: event) else { return }
        lastScrollTimestamp = now
        let action = delta > 0 ? "SCROLL_UP" : "SCROLL_DOWN"
        onTouch?(action, point)
    }
}

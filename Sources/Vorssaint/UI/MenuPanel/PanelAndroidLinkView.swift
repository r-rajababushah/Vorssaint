// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Compact hosted Android Link utility inside the menu bar panel and Dynamic Island.
struct PanelAndroidLinkView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = AndroidLinkService.shared
    @AppStorage(DefaultsKey.androidLinkRequirePin) private var requirePin = false

    var onClose: () -> Void

    private var strings: AndroidLinkFeatureStrings { FeatureStrings.androidLink(l10n.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            statusCard
            if service.isConnected {
                quickActionsRow
                recentNotificationsSection
            } else {
                pairPreviewCard
            }
        }
        .onAppear {
            PanelInteractionState.shared.viewKeepsPopoverOpen = true
            service.startIfEnabled()
            service.refreshInterfaces()
            service.refreshADBStatus()
        }
        .onDisappear {
            PanelInteractionState.shared.viewKeepsPopoverOpen = false
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label(strings.title, systemImage: "iphone.and.arrow.forward")
                .font(.system(size: 12, weight: .semibold))
            Spacer()
            Button {
                SettingsRouter.shared.page = .androidLink
                appDelegate()?.openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(l10n.s.menuSettings)
            .accessibilityLabel(l10n.s.menuSettings)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(l10n.s.uninstallerCancel)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(service.isConnected ? Color.green : (service.isListening ? Color.orange : Color.secondary))
                    .frame(width: 7, height: 7)
                Text(
                    service.isConnected
                        ? String(format: strings.connectedFormat, service.connectedDeviceName)
                        : (service.isListening ? strings.listening : strings.disconnected)
                )
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                Spacer()
                if service.isConnected, let battery = service.phoneBatteryLevel {
                    Text("\(battery)%")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 6) {
                Button {
                    AndroidLinkWindowController.shared.show(initialTab: service.isConnected ? .mirror : .pair)
                } label: {
                    Label(strings.openWorkspace, systemImage: "macwindow")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if service.isConnected {
                    Button(strings.disconnectButton) {
                        service.disconnectClient()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        service.connectUSB()
                    } label: {
                        if service.isUSBConnecting {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label(strings.connectUSB, systemImage: "cable.connector")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(service.isUSBConnecting)
                }
            }
        }
        .panelCard()
    }

    private var quickActionsRow: some View {
        HStack(spacing: 6) {
            Button {
                service.captureAndSendScreenshot()
            } label: {
                Label(strings.sendScreenshot, systemImage: "camera.viewfinder")
                    .font(.system(size: 10))
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.mini)
            .buttonStyle(.bordered)
            .disabled(service.isCapturingScreenshot)

            Button {
                service.sendCurrentClipboard()
            } label: {
                Label(strings.sendClipboard, systemImage: "doc.on.clipboard")
                    .font(.system(size: 10))
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.mini)
            .buttonStyle(.bordered)

            Button {
                NSWorkspace.shared.open(service.downloadsDirectory())
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 10.5))
            }
            .controlSize(.mini)
            .buttonStyle(.bordered)
            .help(strings.openFolder)
        }
    }

    @ViewBuilder
    private var recentNotificationsSection: some View {
        if service.notifications.isEmpty {
            Text(strings.noNotifications)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .panelCard()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(service.notifications.prefix(3)) { notif in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(notif.appName)  •  \(notif.title)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                            if !notif.text.isEmpty {
                                Text(notif.text)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Button {
                            service.dismissNotification(key: notif.key)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(strings.dismissButton)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .panelCard()
        }
    }

    private var pairPreviewCard: some View {
        HStack(spacing: 10) {
            if let qrImage = AndroidLinkNetworkInfo.qrImage(for: service.qrPayload(), size: 120) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 74, height: 74)
                    .padding(4)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.qrCaption)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let primary = service.primaryInterface {
                    Text("\(primary.kindLabel): \(primary.address)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                if requirePin {
                    Text(String(format: strings.pinFormat, service.pairingPin))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                }
            }
            Spacer(minLength: 0)
        }
        .panelCard()
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// Grouped Settings card for Android-to-Mac USB Tethering (RNDIS bridge, NCM/ECM monitor, ADB proxy).
struct USBTetheringSettingsCard: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = USBTetheringService.shared

    private var strings: USBTetheringFeatureStrings {
        FeatureStrings.usbTethering(l10n.language)
    }

    var body: some View {
        SettingsCard(title: strings.title) {
            SettingsRow(
                symbol: "personalhotspot",
                title: strings.enableFeature,
                caption: strings.enableFeatureCaption
            ) {
                Toggle(
                    strings.enableFeature,
                    isOn: Binding(
                        get: { service.isEnabled },
                        set: { service.isEnabled = $0 }
                    )
                )
                .labelsHidden()
            }

            if service.isEnabled {
                statusBanner

                if service.accessState != .enabled || service.helperError {
                    helperAccessBanner
                }

                if let banner = service.statusBanner, !banner.isEmpty {
                    Text(banner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, settingsRowTextInset)
                }

                if let err = service.lastError, !err.isEmpty {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.leading, settingsRowTextInset)
                }

                Divider()

                controlsRow

                if !service.activeInterfaceName.isEmpty || service.activeDHCP != nil {
                    Divider()
                    detailsGrid
                }

                Divider()

                SettingsRow(
                    symbol: "bolt.horizontal.circle",
                    title: strings.autoStart,
                    caption: strings.autoStartCaption
                ) {
                    Toggle(
                        strings.autoStart,
                        isOn: Binding(
                            get: { service.autoStart },
                            set: { service.autoStart = $0 }
                        )
                    )
                    .labelsHidden()
                }

                Divider()

                SettingsRow(
                    symbol: "arrow.triangle.branch",
                    title: strings.preferUSBRoute,
                    caption: strings.preferUSBRouteCaption
                ) {
                    Toggle(
                        strings.preferUSBRoute,
                        isOn: Binding(
                            get: { service.preferUSBRoute },
                            set: { service.preferUSBRoute = $0 }
                        )
                    )
                    .labelsHidden()
                }

                Divider()

                SettingsRow(
                    symbol: "network.badge.shield.half.filled",
                    title: strings.adbSystemProxyLabel,
                    caption: strings.adbSystemProxyCaption
                ) {
                    Toggle(
                        strings.adbSystemProxyLabel,
                        isOn: Binding(
                            get: { service.adbSystemProxy },
                            set: { service.adbSystemProxy = $0 }
                        )
                    )
                    .labelsHidden()
                }
            }
        }
        .onAppear {
            service.beginUIRefresh()
        }
        .onDisappear {
            service.endUIRefresh()
        }
    }

    private var statusBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(primaryStatusTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                    if let badge = modeBadgeText {
                        Text(badge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(secondaryStatusSubtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if service.sessionState == .connected && service.connectionKind != .adbProxy {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("↓ \(USBTetheringPolicy.formatSpeed(bytesPerSecond: service.downloadBytesPerSec))")
                        .font(.caption2.monospacedDigit())
                    Text("↑ \(USBTetheringPolicy.formatSpeed(bytesPerSecond: service.uploadBytesPerSec))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.leading, settingsRowTextInset)
    }

    private var controlsRow: some View {
        HStack(spacing: 8) {
            if service.connectionKind == .rndisBridge && service.sessionState != .idle {
                Button(strings.disconnectButton) {
                    service.stopTethering()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(service.isWorking)
            } else if service.primaryDevice?.mode == .rndis {
                Button(strings.connectButton) {
                    service.startTethering()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(service.isWorking)
            }

            if !service.activeInterfaceName.isEmpty, service.connectionKind != .adbProxy {
                Button(strings.renewDHCPButton) {
                    service.renewDHCP()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(service.isWorking)
            }

            Button {
                service.openPhoneTetheringSettings()
            } label: {
                Label(strings.openPhoneSettingsButton, systemImage: "iphone.radiowaves.left.and.right")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)

            Button(service.adbProxyRunning ? strings.stopADBProxyButton : strings.startADBProxyButton) {
                if service.adbProxyRunning {
                    service.stopADBProxy()
                } else {
                    service.startADBProxy()
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(service.isWorking)

            Spacer()

            Button {
                service.refreshNow(forceADB: true)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .help(strings.refreshButton)
        }
        .padding(.leading, settingsRowTextInset)
    }

    private var detailsGrid: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !service.activeInterfaceName.isEmpty {
                detailLine(strings.interfaceLabel, value: service.activeInterfaceName)
            }
            if let ip = service.activeDHCP?.ipAddress {
                detailLine(strings.ipAddressLabel, value: ip)
            }
            if let router = service.activeDHCP?.router {
                detailLine(strings.routerLabel, value: router)
            }
            if let dns = service.activeDHCP?.dnsServers, !dns.isEmpty {
                detailLine(strings.dnsLabel, value: dns.joined(separator: ", "))
            }
            if service.connectionKind != .adbProxy && (service.rxBytes > 0 || service.txBytes > 0) {
                detailLine(
                    strings.totalLabel,
                    value: "↓ \(USBTetheringPolicy.formatByteCount(service.rxBytes))  ↑ \(USBTetheringPolicy.formatByteCount(service.txBytes))"
                )
            }
        }
        .padding(.leading, settingsRowTextInset)
    }

    private func detailLine(_ label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }

    private var helperAccessBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
                Text(strings.statusHelperRequired)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Button(helperActionTitle) {
                    service.authorize()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(service.isWorking)
            }
            Text(strings.helperExplanation)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
        )
        .padding(.leading, settingsRowTextInset)
    }

    private var helperActionTitle: String {
        switch service.accessState {
        case .requiresApproval: return strings.openApprovalButton
        case .enabled, .notRegistered, .unavailable: return strings.authorizeButton
        }
    }

    private var statusColor: Color {
        switch service.sessionState {
        case .connected: return .green
        case .starting, .configuringDHCP: return .orange
        case .error: return .red
        case .idle:
            if service.primaryDevice?.mode == .rndis { return .orange }
            return .secondary
        }
    }

    private var primaryStatusTitle: String {
        if let dev = service.primaryDevice {
            switch service.sessionState {
            case .connected:
                return "\(dev.displayName) - \(strings.statusConnected)"
            case .starting, .configuringDHCP:
                return "\(dev.displayName) - \(strings.statusConfiguring)"
            case .error, .idle:
                if dev.mode == .rndis {
                    return "\(dev.displayName) - \(strings.statusReadyRNDIS)"
                }
                return dev.displayName
            }
        }
        if service.adbProxyRunning {
            return strings.modeADBProxy
        }
        return strings.statusNoTethering
    }

    private var secondaryStatusSubtitle: String {
        if let dev = service.primaryDevice, dev.mode != .rndis && !dev.mode.isNativeEthernet && !service.adbProxyRunning {
            return strings.usbPhoneHint
        }
        if service.connectionKind == .adbProxy {
            return String(format: strings.adbProxyPortFormat, Int(USBTetheringPolicy.adbProxyPort))
        }
        if !service.activeInterfaceName.isEmpty {
            if let ip = service.activeDHCP?.ipAddress {
                return "\(service.activeInterfaceName) • \(ip)"
            }
            return service.activeInterfaceName
        }
        return strings.usbPhoneHint
    }

    private var modeBadgeText: String? {
        switch service.connectionKind {
        case .rndisBridge: return strings.modeRNDIS
        case .nativeNCM: return strings.modeNativeNCM
        case .nativeECM: return strings.modeNativeECM
        case .adbProxy: return strings.modeADBProxy
        case .none:
            if let dev = service.primaryDevice {
                if dev.mode == .rndis { return strings.modeRNDIS }
                if !dev.mode.isNativeEthernet { return strings.modeNotTethered }
            }
            return nil
        }
    }
}

/// Compact hosted USB Tethering utility inside the menu bar panel.
struct PanelUSBTetheringView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = USBTetheringService.shared

    var onClose: () -> Void

    private var strings: USBTetheringFeatureStrings {
        FeatureStrings.usbTethering(l10n.language)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            statusCard
            actionsCard
            if let err = service.lastError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let banner = service.statusBanner, !banner.isEmpty {
                Text(banner)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            PanelInteractionState.shared.viewKeepsPopoverOpen = true
            service.beginUIRefresh()
        }
        .onDisappear {
            PanelInteractionState.shared.viewKeepsPopoverOpen = false
            service.endUIRefresh()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label(strings.title, systemImage: "personalhotspot")
                .font(.system(size: 12, weight: .semibold))
            Spacer()
            Button {
                SettingsRouter.shared.request(FeatureSettingsDestination(.androidLink, sectionAnchor: .usbTethering))
                appDelegate()?.openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(l10n.s.menuSettings)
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusHeadline)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if service.sessionState == .connected && service.connectionKind != .adbProxy {
                    Text("↓ \(USBTetheringPolicy.formatSpeed(bytesPerSecond: service.downloadBytesPerSec))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            if !service.activeInterfaceName.isEmpty || service.activeDHCP?.ipAddress != nil {
                HStack(spacing: 8) {
                    if !service.activeInterfaceName.isEmpty {
                        Text(service.activeInterfaceName)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if let ip = service.activeDHCP?.ipAddress {
                        Text(ip)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if service.connectionKind != .adbProxy && (service.rxBytes > 0 || service.txBytes > 0) {
                        Text(USBTetheringPolicy.formatByteCount(service.rxBytes + service.txBytes))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(strings.usbPhoneHint)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .panelCard()
    }

    private var actionsCard: some View {
        VStack(spacing: 6) {
            if service.accessState != .enabled && service.primaryDevice?.mode == .rndis {
                Button(strings.authorizeButton) {
                    service.authorize()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            } else if service.connectionKind == .rndisBridge && service.sessionState != .idle {
                HStack(spacing: 6) {
                    Button(strings.disconnectButton) {
                        service.stopTethering()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)

                    Button(strings.renewDHCPButton) {
                        service.renewDHCP()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if service.primaryDevice?.mode == .rndis {
                Button {
                    service.startTethering()
                } label: {
                    Label(strings.connectButton, systemImage: "personalhotspot")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.isWorking)
            }

            HStack(spacing: 6) {
                Button {
                    service.openPhoneTetheringSettings()
                } label: {
                    Label(strings.openPhoneSettingsButton, systemImage: "iphone.radiowaves.left.and.right")
                        .font(.system(size: 10.5))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(service.adbProxyRunning ? strings.stopADBProxyButton : strings.startADBProxyButton) {
                    if service.adbProxyRunning {
                        service.stopADBProxy()
                    } else {
                        service.startADBProxy()
                    }
                }
                .font(.system(size: 10.5))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(service.isWorking)

                Button {
                    service.refreshNow(forceADB: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(strings.refreshButton)
            }
        }
    }

    private var statusColor: Color {
        switch service.sessionState {
        case .connected: return .green
        case .starting, .configuringDHCP: return .orange
        case .error: return .red
        case .idle:
            return service.primaryDevice?.mode == .rndis ? .orange : .secondary
        }
    }

    private var statusHeadline: String {
        if let dev = service.primaryDevice {
            if service.sessionState == .connected {
                return "\(dev.displayName) - \(strings.statusConnected)"
            }
            if dev.mode == .rndis {
                return "\(dev.displayName) - \(strings.statusReadyRNDIS)"
            }
            return dev.displayName
        }
        return service.adbProxyRunning ? strings.modeADBProxy : strings.statusNoTethering
    }
}

/// Compact inline card shown in the Android Link Workspace Pair tab when USB Tethering is available.
struct USBTetheringWorkspaceQuickStrip: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = USBTetheringService.shared

    private var strings: USBTetheringFeatureStrings {
        FeatureStrings.usbTethering(l10n.language)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(strings.title, systemImage: "personalhotspot")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if service.sessionState == .connected {
                    Text(service.connectionKind == .adbProxy ? strings.modeADBProxy : strings.statusConnected)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 6) {
                if service.primaryDevice?.mode == .rndis && service.sessionState == .idle {
                    Button(strings.connectButton) {
                        service.startTethering()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                } else if service.connectionKind == .rndisBridge && service.sessionState != .idle {
                    Button(strings.disconnectButton) {
                        service.stopTethering()
                    }
                    .controlSize(.small)
                }

                Button(strings.openPhoneSettingsButton) {
                    service.openPhoneTetheringSettings()
                }
                .controlSize(.small)

                Button(service.adbProxyRunning ? strings.stopADBProxyButton : strings.startADBProxyButton) {
                    if service.adbProxyRunning {
                        service.stopADBProxy()
                    } else {
                        service.startADBProxy()
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .onAppear {
            service.beginUIRefresh()
        }
        .onDisappear {
            service.endUIRefresh()
        }
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

struct AndroidLinkSettingsView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var features = FeatureRuntime.shared
    @ObservedObject private var service = AndroidLinkService.shared

    @AppStorage(DefaultsKey.androidLinkEnabled) private var serviceEnabled = true
    @AppStorage(DefaultsKey.androidLinkClipboardSync) private var clipboardSync = true
    @AppStorage(DefaultsKey.androidLinkNotificationsEnabled) private var notificationsEnabled = true
    @AppStorage(DefaultsKey.androidLinkNotificationPopupEnabled) private var floatingPopup = true
    @AppStorage(DefaultsKey.androidLinkAllowRemoteLock) private var allowRemoteLock = true
    @AppStorage(DefaultsKey.androidLinkRequirePin) private var requirePin = false
    @AppStorage(DefaultsKey.androidLinkMirrorQuality)
    private var mirrorQuality = AndroidLinkSupport.defaultMirrorQuality
    @AppStorage(DefaultsKey.androidLinkDownloadsFolder) private var downloadsFolder = ""

    private var strings: AndroidLinkFeatureStrings { FeatureStrings.androidLink(l10n.language) }
    private var usbStrings: USBTetheringFeatureStrings { FeatureStrings.usbTethering(l10n.language) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(features.isAvailable(.androidLink) ? strings.title : usbStrings.title)
                            .font(.title2.bold())
                        Text(features.isAvailable(.androidLink) ? strings.hubDescription : usbStrings.hubDescription)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if features.isAvailable(.androidLink) {
                        Button {
                            AndroidLinkWindowController.shared.show(initialTab: service.isConnected ? .mirror : .pair)
                        } label: {
                            Label(strings.openWorkspace, systemImage: "macwindow")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                if features.isAvailable(.androidLink) {
                    connectionCard
                    syncAndControlCard
                    storageAndMirrorCard
                }

                if features.isAvailable(.usbTethering) {
                    USBTetheringSettingsCard()
                        .settingsSectionAnchor(.usbTethering, cornerRadius: 16)
                }
            }
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(22)
        }
        .toggleStyle(.switch)
    }

    private var connectionCard: some View {
        SettingsCard(title: strings.title) {
            SettingsRow(
                symbol: "antenna.radiowaves.left.and.right",
                title: strings.enableService,
                caption: strings.enableCaption
            ) {
                Toggle(strings.enableService, isOn: $serviceEnabled).labelsHidden()
            }
            .onChange(of: serviceEnabled) { _, _ in
                AndroidLinkService.shared.startIfEnabled()
            }

            Divider()

            SettingsRow(
                symbol: "lock.shield",
                title: strings.requirePin,
                caption: strings.requirePinCaption
            ) {
                Toggle(strings.requirePin, isOn: $requirePin).labelsHidden()
            }
        }
    }

    private var syncAndControlCard: some View {
        SettingsCard(title: strings.notificationsTab) {
            SettingsRow(
                symbol: "doc.on.clipboard",
                title: strings.clipboardSync,
                caption: strings.clipboardSyncCaption
            ) {
                Toggle(strings.clipboardSync, isOn: $clipboardSync).labelsHidden()
            }

            Divider()

            SettingsRow(
                symbol: "bell.badge",
                title: strings.notificationsSync,
                caption: strings.notificationsSyncCaption
            ) {
                Toggle(strings.notificationsSync, isOn: $notificationsEnabled).labelsHidden()
            }

            Divider()

            SettingsRow(
                symbol: "rectangle.topthird.inset.filled",
                title: strings.floatingPopup,
                caption: strings.floatingPopupCaption
            ) {
                Toggle(strings.floatingPopup, isOn: $floatingPopup).labelsHidden()
            }
            .disabled(!notificationsEnabled)
            .opacity(notificationsEnabled ? 1 : 0.45)

            Divider()

            SettingsRow(
                symbol: "lock.display",
                title: strings.allowRemoteLock,
                caption: strings.allowRemoteLockCaption
            ) {
                Toggle(strings.allowRemoteLock, isOn: $allowRemoteLock).labelsHidden()
            }
        }
    }

    private var storageAndMirrorCard: some View {
        SettingsCard(title: strings.filesTab) {
            SettingsRow(
                symbol: "slider.horizontal.3",
                title: strings.mirrorQualityLabel
            ) {
                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: { Double(AndroidLinkSupport.sanitizedMirrorQuality(mirrorQuality)) },
                            set: { newValue in
                                let sanitized = AndroidLinkSupport.sanitizedMirrorQuality(Int(newValue.rounded()))
                                mirrorQuality = sanitized
                                service.updateMirrorQuality(sanitized)
                            }
                        ),
                        in: Double(AndroidLinkSupport.minMirrorQuality)...Double(AndroidLinkSupport.maxMirrorQuality),
                        step: 5
                    )
                    .frame(width: 140)
                    Text("\(AndroidLinkSupport.sanitizedMirrorQuality(mirrorQuality))%")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            }

            Divider()

            let resolvedDir = AndroidLinkSupport.resolvedDownloadsDirectory(storedPath: downloadsFolder)
            SettingsRow(
                symbol: "folder",
                title: strings.saveFolderLabel,
                caption: resolvedDir.path
            ) {
                HStack(spacing: 6) {
                    Button(strings.chooseFolder) {
                        chooseDownloadsFolder(startingAt: resolvedDir)
                    }
                    .controlSize(.small)
                    Button(strings.openFolder) {
                        try? FileManager.default.createDirectory(at: resolvedDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(resolvedDir)
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func chooseDownloadsFolder(startingAt current: URL) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = current
        if panel.runModal() == .OK, let selected = panel.url {
            downloadsFolder = selected.path
        }
    }
}

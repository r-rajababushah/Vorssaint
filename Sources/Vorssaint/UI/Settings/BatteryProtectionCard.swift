// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Grouped Settings card for charging limit control ("Battery protection") on
/// supported MacBooks.
struct BatteryProtectionSettingsCard: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = BatteryProtectionService.shared

    private var strings: BatteryProtectionFeatureStrings {
        FeatureStrings.batteryProtection(l10n.language)
    }

    var body: some View {
        SettingsCard(title: strings.title) {
            if service.isSupportedHardware {
                SettingsRow(
                    symbol: "battery.75percent",
                    title: strings.enableLabel,
                    caption: strings.description
                ) {
                    Toggle(
                        strings.enableLabel,
                        isOn: Binding(
                            get: { service.isEnabled },
                            set: { newValue in
                                if newValue {
                                    if service.mode == .off {
                                        service.mode = .balanced90
                                    } else {
                                        service.isEnabled = true
                                    }
                                } else {
                                    service.isEnabled = false
                                }
                            }
                        )
                    )
                    .labelsHidden()
                }

                statusBanner

                if service.accessState != .enabled || service.helperError {
                    helperAccessBanner
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    optionRow(
                        mode: .balanced90,
                        title: strings.balancedTitle,
                        caption: strings.balancedCaption
                    )
                    optionRow(
                        mode: .maximum80,
                        title: strings.maximumTitle,
                        caption: strings.maximumCaption
                    )
                    optionRow(
                        mode: .custom,
                        title: strings.customTitle,
                        caption: strings.customCaption
                    )
                    if service.isEnabled && service.mode == .custom {
                        customLimitControls
                    }
                    optionRow(
                        mode: .off,
                        title: strings.offTitle,
                        caption: strings.offCaption
                    )
                }
            } else {
                SettingsRow(
                    symbol: "battery.75percent",
                    title: strings.enableLabel,
                    caption: strings.unsupportedText
                ) {
                    EmptyView()
                }
            }
        }
        .onAppear {
            service.refresh()
        }
    }

    private var statusBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusSummaryText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                if service.isEnabled, !service.topUpOnce,
                   let hw = service.hardwareStatus?.hardwareLimitByte {
                    Text(String(format: strings.hardwareLimitFormat, hw))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if service.isEnabled {
                Button(service.topUpOnce ? strings.resumeLimitButton : strings.topUpOnceButton) {
                    service.topUpOnce.toggle()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(service.accessState != .enabled)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.leading, settingsRowTextInset)
    }

    private var helperAccessBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
            Text(strings.helperRequired)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(helperActionTitle) {
                service.authorize()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .disabled(service.isWorking)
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
        case .requiresApproval:
            return strings.openLoginItemsButton
        case .enabled:
            return strings.repairButton
        case .notRegistered, .unavailable:
            return strings.authorizeButton
        }
    }

    private func optionRow(mode: BatteryProtectionMode, title: String, caption: String) -> some View {
        let selected = selectedMode == mode
        return Button {
            selectMode(mode)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.7))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                                  lineWidth: selected ? 1.2 : 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var customLimitControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(BatteryProtectionPolicy.presetPercents, id: \.self) { percent in
                    let active = service.customLimitPercent == percent
                    Button("\(percent)%") {
                        service.customLimitPercent = percent
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .tint(active ? .accentColor : nil)
                }
                Spacer()
                Text("\(service.customLimitPercent)%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(service.customLimitPercent) },
                    set: { service.customLimitPercent = Int($0.rounded()) }
                ),
                in: Double(BatteryProtectionPolicy.allowedCustomRange.lowerBound)...Double(BatteryProtectionPolicy.allowedCustomRange.upperBound),
                step: 1
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.30), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.leading, 24)
    }

    private var selectedMode: BatteryProtectionMode {
        guard service.isEnabled else { return .off }
        return service.mode
    }

    private func selectMode(_ mode: BatteryProtectionMode) {
        if service.topUpOnce {
            service.topUpOnce = false
        }
        service.mode = mode
    }

    private var statusColor: Color {
        guard service.accessState == .enabled, !service.helperError else { return .orange }
        guard service.isEnabled, !service.topUpOnce else { return .secondary }
        if let telemetry = service.telemetry, telemetry.externalConnected, !telemetry.isCharging {
            return .green
        }
        return .accentColor
    }

    private var statusSummaryText: String {
        let target = service.effectiveDisplayTargetPercent
        guard target < 100 else { return strings.fullChargeStatus }
        guard let t = service.telemetry else {
            return String(format: strings.limitFormat, target)
        }
        if t.externalConnected {
            if !t.isCharging || t.uiPercent >= target {
                return String(format: strings.pausedStatusFormat, target, t.uiPercent)
            }
            return String(format: strings.chargingTowardFormat, target, t.uiPercent)
        }
        return String(format: strings.onBatteryStatusFormat, t.uiPercent, target)
    }
}

/// Compact menu bar control inside `PowerSection` for 1-click 80% / 90% / Off switching.
struct BatteryProtectionPanelRow: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = BatteryProtectionService.shared

    private var strings: BatteryProtectionFeatureStrings {
        FeatureStrings.batteryProtection(l10n.language)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "battery.75percent")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(statusTint)
                    .frame(width: 14)
                Text(strings.title)
                    .font(.system(size: 10.5, weight: .semibold))
                Spacer()
                Text(badgeText)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(statusTint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(statusTint.opacity(0.12), in: Capsule())

                Button {
                    SettingsRouter.shared.request(
                        FeatureSettingsDestination(.energy, sectionAnchor: .batteryProtection)
                    )
                    appDelegate()?.openSettingsWindow()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(l10n.s.menuSettings)
            }

            HStack(spacing: 5) {
                modeChip(title: "Off", active: !service.isEnabled) {
                    service.isEnabled = false
                }
                modeChip(title: "80%", active: service.isEnabled && !service.topUpOnce && service.effectiveDisplayTargetPercent == 80) {
                    service.topUpOnce = false
                    service.mode = .maximum80
                }
                modeChip(title: "90%", active: service.isEnabled && !service.topUpOnce && service.effectiveDisplayTargetPercent == 90) {
                    service.topUpOnce = false
                    service.mode = .balanced90
                }
                if service.isEnabled && service.mode == .custom && ![80, 90].contains(service.customLimitPercent) {
                    modeChip(title: "\(service.customLimitPercent)%", active: !service.topUpOnce) {
                        service.topUpOnce = false
                    }
                }
                if service.accessState != .enabled || service.helperError {
                    Spacer(minLength: 4)
                    Button(service.accessState == .requiresApproval ? strings.openLoginItemsButton : strings.authorizeButton) {
                        service.authorize()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                } else if service.isEnabled {
                    Spacer(minLength: 4)
                    Button(service.topUpOnce ? strings.resumeLimitButton : "100%") {
                        service.topUpOnce.toggle()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .help(strings.topUpOnceButton)
                }
            }
        }
        .onAppear {
            service.refresh()
        }
    }

    private func modeChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 10, weight: .medium))
            .controlSize(.mini)
            .buttonStyle(.bordered)
            .tint(active ? .accentColor : nil)
    }

    private var statusTint: Color {
        guard service.accessState == .enabled, !service.helperError else { return .orange }
        guard service.isEnabled else { return .secondary }
        if service.topUpOnce { return .orange }
        if let t = service.telemetry, t.externalConnected, !t.isCharging || t.uiPercent >= service.effectiveDisplayTargetPercent {
            return .green
        }
        return .accentColor
    }

    private var badgeText: String {
        if service.topUpOnce { return strings.topUpActiveBadge }
        let target = service.effectiveDisplayTargetPercent
        guard target < 100 else { return "100%" }
        return String(format: strings.limitFormat, target)
    }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// Presents transient floating Vorssaint glass banners for incoming Android notifications
/// with inline Quick Reply and Android action buttons.
@MainActor
final class AndroidNotificationPopupManager {
    static let shared = AndroidNotificationPopupManager()

    private var panel: NSPanel?
    private var dismissTimer: Timer?
    private var currentKey: String?

    private init() {}

    func show(_ notification: AndroidPhoneNotification, service: AndroidLinkService) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        currentKey = notification.key

        let strings = FeatureStrings.androidLink(L10n.shared.language)
        let cardView = AndroidNotificationPopupCard(
            notification: notification,
            strings: strings,
            onReply: { [weak self, weak service] text in
                service?.replyToNotification(key: notification.key, text: text)
                self?.dismiss()
            },
            onAction: { [weak self, weak service] actionIndex in
                service?.triggerNotificationAction(key: notification.key, actionIndex: actionIndex)
                self?.dismiss()
            },
            onDismiss: { [weak self, weak service] in
                service?.dismissNotification(key: notification.key)
                self?.dismiss()
            },
            onBeginTyping: { [weak self] in
                self?.dismissTimer?.invalidate()
                self?.dismissTimer = nil
            }
        )

        let hosting = NSHostingController(rootView: cardView)
        hosting.view.setFrameSize(NSSize(width: 348, height: 180))
        let targetSize = hosting.sizeThatFits(in: NSSize(width: 348, height: 320))
        let panelWidth: CGFloat = 348
        let panelHeight = max(84, min(320, targetSize.height))

        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: visibleFrame.maxX - panelWidth - 16,
            y: visibleFrame.maxY - panelHeight - 12
        )
        let frame = NSRect(origin: origin, size: NSSize(width: panelWidth, height: panelHeight))

        if panel == nil {
            let newPanel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isFloatingPanel = true
            newPanel.level = .statusBar
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            newPanel.backgroundColor = .clear
            newPanel.isOpaque = false
            newPanel.hasShadow = true
            panel = newPanel
        }

        guard let activePanel = panel else { return }
        activePanel.contentViewController = hosting
        activePanel.setFrame(frame, display: true)
        activePanel.alphaValue = 0
        activePanel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            activePanel.animator().alphaValue = 1
        }

        let timer = Timer(timeInterval: 7.5, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.dismiss()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dismissTimer = timer
    }

    func dismiss(matchingKey key: String?) {
        if let key, key != currentKey { return }
        dismiss()
    }

    func dismiss() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        currentKey = nil
        guard let activePanel = panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            activePanel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                activePanel.orderOut(nil)
            }
        })
    }
}

private struct AndroidNotificationPopupCard: View {
    let notification: AndroidPhoneNotification
    let strings: AndroidLinkFeatureStrings
    let onReply: (String) -> Void
    let onAction: (Int) -> Void
    let onDismiss: () -> Void
    let onBeginTyping: () -> Void

    @State private var isReplying = false
    @State private var replyText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "iphone.gen3")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(.primary.opacity(0.08)))

                VStack(alignment: .leading, spacing: 1) {
                    Text(notification.appName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if !notification.title.isEmpty {
                        Text(notification.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help(strings.dismissButton)
            }

            if !notification.text.isEmpty {
                Text(notification.text)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineLimit(3)
            }

            let extraActions = (notification.actions ?? []).filter { !$0.isReply }.prefix(2)
            if notification.canReply || !extraActions.isEmpty {
                HStack(spacing: 6) {
                    if notification.canReply {
                        Button(strings.replyButton) {
                            onBeginTyping()
                            isReplying.toggle()
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                    ForEach(Array(extraActions)) { action in
                        Button(action.title) {
                            onAction(action.index)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                    Spacer()
                }
            }

            if isReplying {
                HStack(spacing: 6) {
                    TextField(strings.replyPlaceholder, text: $replyText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            guard !replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            onReply(replyText)
                        }
                    Button(strings.sendText) {
                        onReply(replyText)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(12)
        .frame(width: 348, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
        )
    }
}

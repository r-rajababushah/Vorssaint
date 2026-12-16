// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import os.log
import UserNotifications

enum Notifier {
    static let whatsAppOrganizerUndoActionIdentifier =
        "com.vorssaint.notification.whatsapp-organizer.undo"
    private static let whatsAppOrganizerTransactionKey =
        "com.vorssaint.notification.whatsapp-organizer.transaction"
    private static let whatsAppOrganizerCategoryIdentifier =
        "com.vorssaint.notification.whatsapp-organizer"
    private static let androidPhoneReplyActionIdentifier =
        "com.vorssaint.notification.android-phone.reply"
    private static let androidPhoneDismissActionIdentifier =
        "com.vorssaint.notification.android-phone.dismiss"
    private static let androidPhoneKeyUserInfoKey =
        "com.vorssaint.notification.android-phone.key"
    private static let androidPhoneReplyCategoryIdentifier =
        "com.vorssaint.notification.android-phone.reply-category"
    private static let androidPhoneBasicCategoryIdentifier =
        "com.vorssaint.notification.android-phone.basic-category"
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vorssaint",
                                    category: "notifications")

    enum AndroidPhoneNotificationAction: Equatable {
        case reply(key: String, text: String)
        case dismiss(key: String)
    }

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            // A denied prompt is the user's call; a request that ERRORS means
            // notifications silently cannot work at all — leave a trace so
            // that state is diagnosable instead of invisible.
            if let error {
                log.error("notification authorization failed: \(error.localizedDescription, privacy: .public)")
            } else if !granted {
                log.notice("notification authorization not granted")
            }
        }
    }

    /// Reports on the main queue whether Notification Center accepted the request.
    static func post(title: String, body: String, completion: ((Bool) -> Void)? = nil) {
        post(title: title, body: body, categoryIdentifier: nil, userInfo: [:], completion: completion)
    }

    static func postWhatsAppOrganization(title: String,
                                         body: String,
                                         undoTitle: String,
                                         transactionID: UUID) {
        let center = UNUserNotificationCenter.current()
        let undo = UNNotificationAction(
            identifier: whatsAppOrganizerUndoActionIdentifier,
            title: undoTitle,
            options: [.foreground])
        center.getNotificationCategories { existing in
            var categories = existing.filter { $0.identifier != whatsAppOrganizerCategoryIdentifier }
            categories.insert(
                UNNotificationCategory(identifier: whatsAppOrganizerCategoryIdentifier,
                                       actions: [undo], intentIdentifiers: [], options: [])
            )
            center.setNotificationCategories(categories)
            post(title: title, body: body,
                 categoryIdentifier: whatsAppOrganizerCategoryIdentifier,
                 userInfo: [whatsAppOrganizerTransactionKey: transactionID.uuidString])
        }
    }

    static func whatsAppOrganizerTransactionID(from response: UNNotificationResponse) -> UUID? {
        guard response.actionIdentifier == whatsAppOrganizerUndoActionIdentifier,
              let raw = response.notification.request.content.userInfo[
                whatsAppOrganizerTransactionKey] as? String else { return nil }
        return UUID(uuidString: raw)
    }

    static func postPhoneNotification(key: String,
                                      title: String,
                                      subtitle: String,
                                      body: String,
                                      canReply: Bool,
                                      replyLabel: String,
                                      replyPlaceholder: String,
                                      dismissLabel: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        let replyAction = UNTextInputNotificationAction(
            identifier: androidPhoneReplyActionIdentifier,
            title: replyLabel,
            options: [],
            textInputButtonTitle: replyLabel,
            textInputPlaceholder: replyPlaceholder
        )
        let dismissAction = UNNotificationAction(
            identifier: androidPhoneDismissActionIdentifier,
            title: dismissLabel,
            options: [.destructive]
        )
        let replyCategory = UNNotificationCategory(
            identifier: androidPhoneReplyCategoryIdentifier,
            actions: [replyAction, dismissAction],
            intentIdentifiers: [],
            options: []
        )
        let basicCategory = UNNotificationCategory(
            identifier: androidPhoneBasicCategoryIdentifier,
            actions: [dismissAction],
            intentIdentifiers: [],
            options: []
        )
        center.getNotificationCategories { existing in
            var categories = existing.filter {
                $0.identifier != androidPhoneReplyCategoryIdentifier
                    && $0.identifier != androidPhoneBasicCategoryIdentifier
            }
            categories.insert(replyCategory)
            categories.insert(basicCategory)
            center.setNotificationCategories(categories)
            post(
                requestIdentifier: "android-phone-\(key)",
                title: title,
                subtitle: subtitle.isEmpty ? nil : subtitle,
                body: body,
                sound: .default,
                categoryIdentifier: canReply
                    ? androidPhoneReplyCategoryIdentifier
                    : androidPhoneBasicCategoryIdentifier,
                userInfo: [androidPhoneKeyUserInfoKey: key]
            )
        }
    }

    static func androidPhoneAction(from response: UNNotificationResponse) -> AndroidPhoneNotificationAction? {
        guard let key = response.notification.request.content.userInfo[
            androidPhoneKeyUserInfoKey] as? String else { return nil }
        if response.actionIdentifier == androidPhoneReplyActionIdentifier,
           let textResponse = response as? UNTextInputNotificationResponse {
            return .reply(key: key, text: textResponse.userText)
        }
        if response.actionIdentifier == androidPhoneDismissActionIdentifier {
            return .dismiss(key: key)
        }
        return nil
    }

    private static func post(requestIdentifier: String = UUID().uuidString,
                             title: String,
                             subtitle: String? = nil,
                             body: String,
                             sound: UNNotificationSound? = nil,
                             categoryIdentifier: String?,
                             userInfo: [AnyHashable: Any],
                             completion: ((Bool) -> Void)? = nil) {
        func finish(accepted: Bool) {
            guard let completion else { return }
            DispatchQueue.main.async { completion(accepted) }
        }

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional else {
                log.notice("notification dropped: authorization status \(settings.authorizationStatus.rawValue)")
                finish(accepted: false)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            if let subtitle { content.subtitle = subtitle }
            content.body = body
            if let sound { content.sound = sound }
            if let categoryIdentifier { content.categoryIdentifier = categoryIdentifier }
            content.userInfo = userInfo
            let request = UNNotificationRequest(identifier: requestIdentifier, content: content, trigger: nil)
            center.add(request) { error in
                if let error {
                    log.error("notification delivery failed: \(error.localizedDescription, privacy: .public)")
                }
                finish(accepted: error == nil)
            }
        }
    }
}

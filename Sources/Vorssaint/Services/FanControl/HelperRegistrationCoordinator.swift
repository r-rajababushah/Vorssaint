// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import os
import ServiceManagement

/// Serializes privileged `SMAppService` re-registration across Fan Control,
/// Battery Protection, and USB Tethering so concurrent `unregister`/`register`
/// calls never wedge macOS `launchd`/`backgroundtaskmanagementd` after app
/// replacements.
@MainActor
final class HelperRegistrationCoordinator {
    static let shared = HelperRegistrationCoordinator()

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vorssaint",
                                    category: "HelperRegistrar")

    private(set) var isReRegistering = false
    private var attemptedForceRecoveryThisLaunch = false
    private var attemptedVersion: String?
    private var waiters: [(Bool) -> Void] = []

    private init() {}

    static var appService: SMAppService {
        SMAppService.daemon(plistName: FanControlIdentifiers.plistName)
    }

    static var helperVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "VorssaintFanControlHelperVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            ?? AppInfo.version
    }

    func recoverIfNeeded(allowWhenVersionMatches: Bool, completion: @escaping @MainActor (Bool) -> Void) {
        let current = Self.helperVersion
        let registered = UserDefaults.standard.string(forKey: DefaultsKey.fanControlHelperVersion) ?? ""

        guard Self.appService.status == .enabled,
              !UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded),
              !UserDefaults.standard.bool(forKey: DefaultsKey.fanControlUnregisterPending) else {
            completion(false)
            return
        }

        if isReRegistering {
            waiters.append(completion)
            return
        }

        if registered == current {
            guard allowWhenVersionMatches, !attemptedForceRecoveryThisLaunch else {
                completion(false)
                return
            }
            attemptedForceRecoveryThisLaunch = true
        } else {
            guard attemptedVersion != current else {
                completion(false)
                return
            }
            attemptedVersion = current
        }

        isReRegistering = true
        waiters.append(completion)
        Self.log.notice("Re-registering Vorssaint helper cleanly (registered=\(registered, privacy: .public), current=\(current, privacy: .public))")

        Task { @MainActor in
            do {
                try await Self.appService.unregister()
            } catch {
                Self.log.warning("Helper unregister warning: \(String(describing: error), privacy: .public)")
            }

            // Give launchd/BTM time to flush the old daemon job before re-submitting.
            try? await Task.sleep(for: .seconds(1.2))

            var enabled = false
            do {
                try Self.appService.register()
                UserDefaults.standard.set(current, forKey: DefaultsKey.fanControlHelperVersion)
                try? await Task.sleep(for: .milliseconds(350))
                enabled = (Self.appService.status == .enabled)
            } catch {
                Self.log.error("Helper register failed: \(String(describing: error), privacy: .public)")
                enabled = (Self.appService.status == .enabled)
            }

            let pending = self.waiters
            self.waiters.removeAll()
            self.isReRegistering = false
            for callback in pending {
                callback(enabled)
            }
        }
    }
}

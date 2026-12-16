// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import Security
import CryptoKit

enum FanControlIdentifiers {
    static let teamID = "3D485NHW29"

    #if VORSSAINT_DEVELOPMENT
    static let appBundleID = "com.vorssaint.utils.dev"
    #else
    static let appBundleID = "com.vorssaint.utils"
    #endif

    static let helperID = "\(appBundleID).fan-control"
    static let plistName = "\(helperID).plist"

    static var appCodeRequirement: String {
        self.codeRequirement(for: self.appBundleID)
    }

    static var helperCodeRequirement: String {
        self.codeRequirement(for: self.helperID)
    }

    private static func codeRequirement(for bundleID: String) -> String {
        if let signingInfo = self.currentSigningInfo(),
           let currentTeamID = signingInfo[kSecCodeInfoTeamIdentifier as String] as? String,
           currentTeamID == self.teamID {
            return "anchor apple generic and certificate leaf[subject.OU] = \"\(self.teamID)\" and identifier \"\(bundleID)\""
        }
        guard let hash = self.leafCertificateSHA1(from: self.currentSigningInfo()) else {
            return "identifier \"\(bundleID)\" and certificate leaf = H\"0000000000000000000000000000000000000000\""
        }
        return "identifier \"\(bundleID)\" and certificate leaf = H\"\(hash)\""
    }

    private static func currentSigningInfo() -> [String: Any]? {
        var dynamicCode: SecCode?
        guard SecCodeCopySelf([], &dynamicCode) == errSecSuccess,
              let selfCode = dynamicCode else {
            return nil
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess,
              let staticSelfCode = staticCode else {
            return nil
        }

        var signingInfo: CFDictionary?
        guard SecCodeCopySigningInformation(staticSelfCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo) == errSecSuccess,
              let info = signingInfo as? [String: Any] else {
            return nil
        }
        return info
    }

    private static func leafCertificateSHA1(from info: [String: Any]?) -> String? {
        guard let info,
              let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else {
            return nil
        }

        let data = SecCertificateCopyData(leaf) as Data
        let digest = Insecure.SHA1.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

@objc protocol FanControlXPCProtocol {
    func status(withReply reply: @escaping (Data) -> Void)
    func startMaximumCooling(withReply reply: @escaping (Data) -> Void)
    func applyConfiguration(_ configuration: Data, withReply reply: @escaping (Data) -> Void)
    func heartbeat(withReply reply: @escaping (Data) -> Void)
    func restoreAutomatic(withReply reply: @escaping (Data) -> Void)
    func restoreOwnedControl(withReply reply: @escaping (Data) -> Void)
    func prepareForUnregister(withReply reply: @escaping (Data) -> Void)
    func batteryProtectionStatus(withReply reply: @escaping (Data) -> Void)
    func applyBatteryProtectionLimit(_ rawPercent: Int, inhibitCharging: Bool, withReply reply: @escaping (Data) -> Void)
    func restoreBatteryCharging(withReply reply: @escaping (Data) -> Void)
    func usbTetheringStatus(withReply reply: @escaping (Data) -> Void)
    func startUSBTetheringRNDIS(_ requestData: Data, withReply reply: @escaping (Data) -> Void)
    func stopUSBTethering(withReply reply: @escaping (Data) -> Void)
    func renewUSBTetheringDHCP(_ requestData: Data, withReply reply: @escaping (Data) -> Void)
    func setUSBTetheringLocalProxy(_ requestData: Data, withReply reply: @escaping (Data) -> Void)
}

enum FanControlIPC {
    static func encode(_ response: FanControlResponse) -> Data {
        // Every value in this closed response model is JSON encodable. Keeping
        // one deterministic fallback avoids ever violating the XPC reply shape.
        (try? JSONEncoder().encode(response))
            ?? Data(#"{"succeeded":false,"snapshot":{"fans":[],"isCooling":false},"error":"controlFailed"}"#.utf8)
    }

    static func decode(_ data: Data) -> FanControlResponse? {
        try? JSONDecoder().decode(FanControlResponse.self, from: data)
    }

    static func encode(_ configuration: FanControlConfiguration) -> Data? {
        try? JSONEncoder().encode(configuration)
    }

    static func decodeConfiguration(_ data: Data) -> FanControlConfiguration? {
        guard let configuration = try? JSONDecoder().decode(FanControlConfiguration.self,
                                                              from: data),
              FanControlPolicy.validConfiguration(configuration) else { return nil }
        return configuration
    }
}

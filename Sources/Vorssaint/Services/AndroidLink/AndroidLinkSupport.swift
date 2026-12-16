// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

/// Wire packet opcodes compatible with the MacLink / Vorssaint Link Android protocol.
enum AndroidLinkPacketType: UInt8, Codable {
    case hello = 0x01
    case helloAck = 0x02
    case ping = 0x03
    case pong = 0x04

    case notificationPost = 0x10
    case notificationRemove = 0x11
    case notificationReply = 0x12
    case notificationDismiss = 0x13
    case notificationAction = 0x14

    case clipboardSync = 0x20

    case fileOffer = 0x30
    case fileChunk = 0x31
    case fileComplete = 0x32

    case screenControlCmd = 0x40
    case inputTouch = 0x41
    case inputNav = 0x42
    case inputText = 0x43

    case screenFrame = 0x50
    case lockMac = 0x60
    case tetherControl = 0x61
}

struct AndroidHelloPayload: Codable, Equatable {
    let deviceName: String
    let platform: String?
    let appVersion: String?
    let batteryLevel: Int?
    let isCharging: Bool?
    let protocolVersion: Int?
    var pairingPin: String?
}

struct AndroidHelloAckPayload: Codable, Equatable {
    let accepted: Bool
    let deviceName: String
    let reason: String?
    let protocolVersion: Int?
}

struct AndroidNotificationActionItem: Codable, Identifiable, Equatable {
    let index: Int
    let title: String
    let isReply: Bool

    var id: Int { index }
}

struct AndroidPhoneNotification: Codable, Identifiable, Equatable {
    let key: String
    let packageName: String
    let appName: String
    let title: String
    let text: String
    let timestamp: Int64
    let canReply: Bool
    let actions: [AndroidNotificationActionItem]?
    let iconBase64: String?

    var id: String { key }
}

struct AndroidNotificationRemovePayload: Codable, Equatable {
    let key: String
}

struct AndroidNotificationReplyPayload: Codable, Equatable {
    let key: String
    let replyText: String
}

struct AndroidNotificationDismissPayload: Codable, Equatable {
    let key: String
}

struct AndroidNotificationActionPayload: Codable, Equatable {
    let key: String
    let actionIndex: Int
}

struct AndroidClipboardSyncPayload: Codable, Equatable {
    let text: String
    let timestamp: Int64
}

struct AndroidFileOfferPayload: Codable, Equatable {
    let transferId: String
    let fileName: String
    let fileSize: Int64
    let mimeType: String
}

struct AndroidFileCompletePayload: Codable, Equatable {
    let transferId: String
    let fileName: String
    let fileSize: Int64
}

struct AndroidScreenControlPayload: Codable, Equatable {
    let command: String
    let quality: Int?
}

struct AndroidInputTouchPayload: Codable, Equatable {
    let action: String
    let x: Double
    let y: Double
}

struct AndroidInputNavPayload: Codable, Equatable {
    let action: String
}

struct AndroidInputTextPayload: Codable, Equatable {
    let text: String
}

struct AndroidLinkFrame: Equatable {
    let type: AndroidLinkPacketType
    let payload: Data
}

enum AndroidLinkConnectionMode: String, Equatable {
    case disconnected
    case wifi
    case usb
}

struct AndroidADBDevice: Identifiable, Equatable {
    let serial: String
    let state: String
    let model: String?

    var id: String { serial }

    var displayName: String {
        if let model, !model.isEmpty { return "\(model) (\(serial))" }
        return serial
    }
}

struct AndroidTransferItem: Identifiable, Equatable {
    enum Direction: Equatable {
        case incoming, outgoing
    }

    enum State: Equatable {
        case active, completed, failed
    }

    let id: String
    let fileName: String
    let totalBytes: Int64
    var transferredBytes: Int64
    let direction: Direction
    var state: State
    var localURL: URL?

    var progress: Double {
        guard totalBytes > 0 else { return state == .completed ? 1.0 : 0.0 }
        return min(1.0, max(0.0, Double(transferredBytes) / Double(totalBytes)))
    }
}

/// Binary packet codec: `[1B type][4B big-endian length][payload]`.
enum AndroidLinkCodec {
    static let maxFramePayloadBytes = 32 * 1024 * 1024

    static func encodePacket(type: AndroidLinkPacketType, payload: Data = Data()) -> Data {
        var packet = Data(capacity: 5 + payload.count)
        packet.append(type.rawValue)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { packet.append(contentsOf: $0) }
        packet.append(payload)
        return packet
    }

    static func encodeJSON<T: Encodable>(_ value: T, type: AndroidLinkPacketType) -> Data? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return encodePacket(type: type, payload: data)
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }

    static func encodeFileChunk(transferId: String, chunk: Data) -> Data? {
        guard let idData = transferId.data(using: .utf8) else { return nil }
        var payload = Data(capacity: 4 + idData.count + chunk.count)
        var idLength = UInt32(idData.count).bigEndian
        withUnsafeBytes(of: &idLength) { payload.append(contentsOf: $0) }
        payload.append(idData)
        payload.append(chunk)
        return encodePacket(type: .fileChunk, payload: payload)
    }

    static func decodeFileChunk(_ payload: Data) -> (transferId: String, chunk: Data)? {
        guard payload.count >= 4 else { return nil }
        let idLength = Int(readUInt32BigEndian(payload, offset: payload.startIndex))
        guard idLength > 0, payload.count >= 4 + idLength else { return nil }
        let idStart = payload.index(payload.startIndex, offsetBy: 4)
        let idEnd = payload.index(idStart, offsetBy: idLength)
        guard let transferId = String(data: payload[idStart..<idEnd], encoding: .utf8) else { return nil }
        return (transferId, Data(payload[idEnd...]))
    }

    static func encodeScreenFrame(width: Int, height: Int, jpegData: Data) -> Data? {
        guard width > 0, height > 0, !jpegData.isEmpty else { return nil }
        var payload = Data(capacity: 8 + jpegData.count)
        var w = UInt32(width).bigEndian
        var h = UInt32(height).bigEndian
        withUnsafeBytes(of: &w) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: &h) { payload.append(contentsOf: $0) }
        payload.append(jpegData)
        return encodePacket(type: .screenFrame, payload: payload)
    }

    static func decodeScreenFrame(_ payload: Data) -> (width: Int, height: Int, jpegData: Data)? {
        guard payload.count > 8 else { return nil }
        let width = Int(readUInt32BigEndian(payload, offset: payload.startIndex))
        let height = Int(readUInt32BigEndian(payload, offset: payload.index(payload.startIndex, offsetBy: 4)))
        guard width > 0, height > 0 else { return nil }
        let imageStart = payload.index(payload.startIndex, offsetBy: 8)
        return (width, height, Data(payload[imageStart...]))
    }

    /// Consumes complete frames from `buffer`. Throws `false` (returns `hadInvalidHeader = true`)
    /// when a frame header declares an oversized length so the caller can drop a corrupted stream.
    static func extractFrames(from buffer: inout Data) -> (frames: [AndroidLinkFrame], oversized: Bool) {
        var frames: [AndroidLinkFrame] = []
        while buffer.count >= 5 {
            let start = buffer.startIndex
            let typeByte = buffer[start]
            let length = Int(readUInt32BigEndian(buffer, offset: buffer.index(start, offsetBy: 1)))
            guard length >= 0, length <= maxFramePayloadBytes else {
                buffer.removeAll(keepingCapacity: false)
                return (frames, true)
            }
            let total = 5 + length
            guard buffer.count >= total else { break }
            let payloadStart = buffer.index(start, offsetBy: 5)
            let payloadEnd = buffer.index(start, offsetBy: total)
            let payload = Data(buffer[payloadStart..<payloadEnd])
            buffer.removeFirst(total)
            if let type = AndroidLinkPacketType(rawValue: typeByte) {
                frames.append(AndroidLinkFrame(type: type, payload: payload))
            }
        }
        return (frames, false)
    }

    private static func readUInt32BigEndian(_ data: Data, offset: Data.Index) -> UInt32 {
        let b0 = UInt32(data[offset]) << 24
        let b1 = UInt32(data[data.index(offset, offsetBy: 1)]) << 16
        let b2 = UInt32(data[data.index(offset, offsetBy: 2)]) << 8
        let b3 = UInt32(data[data.index(offset, offsetBy: 3)])
        return b0 | b1 | b2 | b3
    }
}

/// Pure helpers for pairing, touch coordinate mapping, safe file storage, and ADB discovery.
enum AndroidLinkSupport {
    static let controlPort: UInt16 = 8765
    static let screenPort: UInt16 = 8766
    static let bonjourServiceType = "_maclink._tcp"
    static let defaultFolderName = "Vorssaint Link"
    static let defaultMirrorQuality = 70
    static let minMirrorQuality = 20
    static let maxMirrorQuality = 100
    static let fileChunkSize = 64 * 1024

    static func sanitizedMirrorQuality(_ quality: Int) -> Int {
        guard quality > 0 else { return defaultMirrorQuality }
        return min(maxMirrorQuality, max(minMirrorQuality, quality))
    }

    static func qrPayload(ips: [String],
                          controlPort: UInt16 = controlPort,
                          screenPort: UInt16 = screenPort,
                          pin: String) -> String {
        let joinedIPs = ips.joined(separator: ",")
        let encodedIPs = joinedIPs.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? joinedIPs
        let encodedPin = pin.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? pin
        return "maclink://pair?ips=\(encodedIPs)&port=\(controlPort)&sport=\(screenPort)&pin=\(encodedPin)"
    }

    static func randomPin() -> String {
        String(format: "%04d", Int.random(in: 0...9999))
    }

    static func isLoopbackHost(_ endpointDescription: String) -> Bool {
        endpointDescription.contains("127.0.0.1") || endpointDescription.contains("::1")
    }

    static func pinMatches(expected: String,
                           provided: String?,
                           requirePin: Bool,
                           isLoopback: Bool) -> Bool {
        guard requirePin, !isLoopback else { return true }
        return provided == expected
    }

    /// Maps a point in SwiftUI's top-left viewport space into normalized `[0, 1]` phone
    /// coordinates assuming `.aspectRatio(contentMode: .fit)` centered in `viewportSize`.
    /// Returns `nil` when clicking outside the fitted image rect or when sizes are invalid.
    static func normalizedTouchPoint(location: CGPoint,
                                     viewportSize: CGSize,
                                     imageSize: CGSize) -> CGPoint? {
        guard viewportSize.width > 0, viewportSize.height > 0,
              imageSize.width > 0, imageSize.height > 0 else { return nil }
        let scale = min(viewportSize.width / imageSize.width,
                        viewportSize.height / imageSize.height)
        let renderedWidth = imageSize.width * scale
        let renderedHeight = imageSize.height * scale
        guard renderedWidth > 0, renderedHeight > 0 else { return nil }
        let originX = (viewportSize.width - renderedWidth) / 2
        let originY = (viewportSize.height - renderedHeight) / 2
        let relX = (location.x - originX) / renderedWidth
        let relY = (location.y - originY) / renderedHeight
        guard (-0.01...1.01).contains(relX), (-0.01...1.01).contains(relY) else {
            return nil
        }
        return CGPoint(x: min(1.0, max(0.0, relX)),
                       y: min(1.0, max(0.0, relY)))
    }

    /// Strips directory traversal components so incoming filenames never escape the save folder.
    static func sanitizedFileName(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let leaf = (normalized as NSString).lastPathComponent
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if leaf.isEmpty || leaf == "." || leaf == ".." {
            return "received-file"
        }
        return leaf
    }

    static func uniqueDestinationURL(in directory: URL,
                                     fileName: String,
                                     fileExists: (String) -> Bool = {
                                         FileManager.default.fileExists(atPath: $0)
                                     }) -> URL {
        let safe = sanitizedFileName(fileName)
        let candidate = directory.appendingPathComponent(safe)
        guard fileExists(candidate.path) else { return candidate }
        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        for index in 1...10_000 {
            let nextName = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName)
            if !fileExists(nextURL.path) { return nextURL }
        }
        return directory.appendingPathComponent("\(UUID().uuidString)-\(safe)")
    }

    static func defaultDownloadsDirectory(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        home.appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(defaultFolderName, isDirectory: true)
    }

    static func resolvedDownloadsDirectory(storedPath: String?,
                                           home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        if let storedPath {
            let trimmed = storedPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return URL(fileURLWithPath: trimmed, isDirectory: true)
            }
        }
        return defaultDownloadsDirectory(home: home)
    }

    static func adbExecutableCandidates(homePath: String = NSHomeDirectory(),
                                        pathEnv: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> [String] {
        var candidates = [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "\(homePath)/Library/Android/sdk/platform-tools/adb",
        ]
        for component in pathEnv.split(separator: ":").map(String.init) where !component.isEmpty {
            let entry = (component as NSString).appendingPathComponent("adb")
            if !candidates.contains(entry) { candidates.append(entry) }
        }
        return candidates
    }

    static func adbExecutablePath(candidates: [String] = adbExecutableCandidates(),
                                  isExecutable: (String) -> Bool = {
                                      FileManager.default.isExecutableFile(atPath: $0)
                                  }) -> String? {
        candidates.first(where: isExecutable)
    }

    static func parseADBDevices(_ output: String) -> [AndroidADBDevice] {
        var result: [AndroidADBDevice] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  !line.hasPrefix("List of devices"),
                  !line.hasPrefix("*") else { continue }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { continue }
            let serial = parts[0]
            let state = parts[1]
            let model = parts.dropFirst(2)
                .first { $0.hasPrefix("model:") }
                .map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
            result.append(AndroidADBDevice(serial: serial, state: state, model: model))
        }
        return result
    }

    static func shouldSyncClipboard(incomingText: String,
                                    lastRemoteText: String?,
                                    lastLocalText: String?) -> Bool {
        let trimmed = incomingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return incomingText != lastRemoteText && incomingText != lastLocalText
    }
}

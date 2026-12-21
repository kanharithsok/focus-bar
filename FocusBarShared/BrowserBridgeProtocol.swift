import Foundation

/// Shared contract between the FocusBar app, the `FocusBarBrowserBridge`
/// native-messaging host, and the Zen/Firefox extension.
///
/// Data flow:
///
///     extension ⇄ (native messaging: 4-byte length + JSON) ⇄ FocusBarBrowserBridge
///     FocusBarBrowserBridge ⇄ (Unix socket: one JSON object per line) ⇄ FocusBar.app
///
/// The browser launches the bridge; the bridge connects to the app's
/// user-only socket. No network listener or network request is involved.
enum BrowserBridgeConstants {
    /// Native-messaging host name. Must match the extension's
    /// `runtime.connectNative` argument and the manifest file name.
    static let nativeHostName = "com.kanharithsok.focusbar"
    /// Gecko extension identifier allowed to launch the bridge.
    static let firefoxExtensionID = "focusbar@kanharithsok"
    static let bridgeExecutableName = "FocusBarBrowserBridge"
    static let protocolVersion = 1

    /// Largest message accepted from the browser or the socket. Real messages
    /// are well under 100 KB even with the maximum number of domains.
    static let maximumMessageBytes = 256 * 1024
    /// Matches the helper's hostname limit.
    static let maximumDomains = 2_000

    static let socketFileName = "browser-bridge.sock"

    /// `~/Library/Application Support/FocusBar/browser-bridge.sock`. The app
    /// and the bridge compute this independently from the user's home folder.
    static func defaultSocketURL(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        home
            .appendingPathComponent("Library/Application Support/FocusBar", isDirectory: true)
            .appendingPathComponent(socketFileName)
    }
}

/// One message in either direction. A flat shape keeps the JavaScript side
/// simple; each `type` uses only the fields it needs.
struct BrowserBridgeMessage: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Extension → bridge → app: who is connected.
        case hello
        /// Extension → bridge → app: a navigation to `host` was blocked.
        case blocked
        /// App → bridge → extension: the current block state.
        case state
    }

    var type: Kind
    var protocolVersion: Int?

    // hello
    var browser: String?
    var browserVersion: String?
    var browserBundleID: String?
    var extensionVersion: String?

    // blocked
    var host: String?

    // state
    var active: Bool?
    var domains: [String]?
    var sessionID: String?
    /// Session end, in milliseconds since 1970 (JavaScript `Date` units).
    var endsAt: Double?
    var reason: String?

    static func state(
        active: Bool,
        domains: [String] = [],
        sessionID: UUID? = nil,
        endsAt: Date? = nil,
        reason: String? = nil
    ) -> BrowserBridgeMessage {
        BrowserBridgeMessage(
            type: .state,
            protocolVersion: BrowserBridgeConstants.protocolVersion,
            active: active,
            domains: active ? Array(domains.prefix(BrowserBridgeConstants.maximumDomains)) : [],
            sessionID: active ? sessionID?.uuidString : nil,
            endsAt: active ? endsAt.map { ($0.timeIntervalSince1970 * 1_000).rounded() } : nil,
            reason: reason
        )
    }

    static let inactive = BrowserBridgeMessage.state(active: false)

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> BrowserBridgeMessage {
        try JSONDecoder().decode(BrowserBridgeMessage.self, from: data)
    }
}

/// WebExtension native messaging framing: a 32-bit length in native byte order
/// (little-endian on every Mac FocusBar supports) followed by UTF-8 JSON.
enum NativeMessageFraming {
    enum FramingError: Error, Equatable {
        case tooLarge(Int)
    }

    static func frame(_ payload: Data) throws -> Data {
        guard payload.count <= BrowserBridgeConstants.maximumMessageBytes else {
            throw FramingError.tooLarge(payload.count)
        }
        var length = UInt32(payload.count).littleEndian
        var data = Data(bytes: &length, count: 4)
        data.append(payload)
        return data
    }

    /// Returns the payload length from a 4-byte header, or throws when it
    /// exceeds the limit (a corrupt or hostile stream).
    static func payloadLength(header: Data) throws -> Int {
        precondition(header.count == 4, "Native message headers are 4 bytes")
        let bytes = [UInt8](header)
        let length = Int(bytes[0])
            | Int(bytes[1]) << 8
            | Int(bytes[2]) << 16
            | Int(bytes[3]) << 24
        guard length <= BrowserBridgeConstants.maximumMessageBytes else {
            throw FramingError.tooLarge(length)
        }
        return length
    }
}

/// Splits a byte stream into newline-terminated messages. Used on the local
/// socket between the bridge and the app.
struct LineMessageBuffer {
    enum BufferError: Error, Equatable {
        case lineTooLong
    }

    private var pending = Data()

    static func frame(_ payload: Data) -> Data {
        var data = payload
        data.append(0x0A)
        return data
    }

    /// Appends received bytes and returns every complete, non-empty line.
    mutating func append(_ data: Data) throws -> [Data] {
        pending.append(data)
        var lines: [Data] = []

        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            if !line.isEmpty {
                lines.append(Data(line))
            }
        }

        guard pending.count <= BrowserBridgeConstants.maximumMessageBytes else {
            pending.removeAll()
            throw BufferError.lineTooLong
        }
        return lines
    }
}

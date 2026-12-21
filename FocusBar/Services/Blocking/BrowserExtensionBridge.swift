import Foundation
import Observation

/// Main-actor face of the browser bridge: tracks which Zen/Firefox extensions
/// are connected and publishes the current block state to them.
@MainActor
@Observable
final class BrowserExtensionBridge {
    struct Connection: Identifiable, Equatable, Sendable {
        let id: Int
        var browserName: String?
        var bundleID: String?
        var extensionVersion: String?

        var displayName: String {
            browserName ?? "Browser"
        }
    }

    private(set) var connections: [Connection] = []
    private(set) var isListening = false
    private(set) var lastError: String?

    /// Called with a normalized hostname and the reporting browser's name.
    @ObservationIgnored var onBlocked: ((_ host: String, _ browserName: String) -> Void)?

    @ObservationIgnored private let socketURL: URL
    @ObservationIgnored private var server: BrowserBridgeServer?
    @ObservationIgnored private var currentState: BrowserBridgeMessage = .inactive

    init(socketURL: URL = BrowserBridgeConstants.defaultSocketURL()) {
        self.socketURL = socketURL
    }

    /// Browsers that said hello, in connection order, without duplicates.
    var connectedBrowserNames: [String] {
        var seen = Set<String>()
        return connections.compactMap { connection in
            guard connection.browserName != nil || connection.bundleID != nil else { return nil }
            let name = connection.displayName
            return seen.insert(name).inserted ? name : nil
        }
    }

    var connectedBundleIDs: Set<String> {
        Set(connections.compactMap(\.bundleID))
    }

    /// The connected extension running in `browser`, matched by the bundle ID
    /// the bridge reported, or by the browser's own name when that's missing.
    func connection(for browser: GeckoBrowser) -> Connection? {
        connections.first { connection in
            if let bundleID = connection.bundleID {
                return browser.bundleIDs.contains(bundleID)
            }
            return connection.browserName?.localizedCaseInsensitiveCompare(browser.displayName) == .orderedSame
        }
    }

    var hasConnectedExtension: Bool {
        connections.contains { $0.browserName != nil || $0.bundleID != nil }
    }

    func startListening() {
        guard server == nil else { return }

        let server = BrowserBridgeServer(socketURL: socketURL) { [weak self] event in
            // Main-queue delivery keeps events in order.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.receive(event)
                }
            }
        }

        do {
            try server.start()
        } catch {
            lastError = error.localizedDescription
            isListening = false
            return
        }

        server.publish(currentState)
        self.server = server
        isListening = true
        lastError = nil
    }

    func stopListening() {
        server?.stop()
        server = nil
        connections.removeAll()
        isListening = false
    }

    func publish(_ state: BrowserBridgeMessage) {
        guard state != currentState else { return }
        currentState = state
        server?.publish(state)
    }

    func clearError() {
        lastError = nil
    }

    /// Applies a server event. Internal so tests can drive it directly.
    func receive(_ event: BrowserBridgeServer.Event) {
        switch event {
        case .connected(let id):
            if !connections.contains(where: { $0.id == id }) {
                connections.append(Connection(id: id))
            }
        case .hello(let id, let message):
            let connection = Connection(
                id: id,
                browserName: Self.cleanName(message.browser),
                bundleID: Self.cleanBundleID(message.browserBundleID),
                extensionVersion: Self.cleanName(message.extensionVersion)
            )
            if let index = connections.firstIndex(where: { $0.id == id }) {
                connections[index] = connection
            } else {
                connections.append(connection)
            }
        case .blocked(let id, let host):
            let browser = connections.first { $0.id == id }?.displayName ?? "Browser"
            onBlocked?(host, browser)
        case .disconnected(let id):
            connections.removeAll { $0.id == id }
        }
    }

    private static func cleanName(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return String(trimmed.prefix(40))
    }

    private static func cleanBundleID(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.count <= 255 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-"))
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value
    }
}

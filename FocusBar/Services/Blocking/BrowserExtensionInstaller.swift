import AppKit
import Foundation
import Observation

/// A Gecko-based browser that can host the FocusBar extension.
struct GeckoBrowser: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let bundleIDs: [String]
    /// Whether the browser installs an extension that Mozilla hasn't signed,
    /// once the user sets `xpinstall.signatures.required` to false.
    let acceptsUnsignedPackages: Bool
}

enum GeckoBrowsers {
    /// Zen is built without Mozilla's mandatory-signing flag
    /// (`MOZ_REQUIRE_SIGNING` is false in Zen 1.27.1b), so its
    /// `xpinstall.signatures.required` preference is honored.
    static let zen = GeckoBrowser(
        id: "zen",
        displayName: "Zen",
        bundleIDs: ["app.zen-browser.zen"],
        acceptsUnsignedPackages: true
    )

    /// Release Firefox always requires Mozilla's signature.
    static let firefox = GeckoBrowser(
        id: "firefox",
        displayName: "Firefox",
        bundleIDs: [
            "org.mozilla.firefox",
            "org.mozilla.firefoxdeveloperedition",
            "org.mozilla.nightly"
        ],
        acceptsUnsignedPackages: false
    )

    static let all = [zen, firefox]

    /// Gecko on macOS reads per-user native-messaging manifests only from this
    /// folder, relative to `~/Library/Application Support`. Zen uses it too
    /// (verified with Zen 1.27.1b, which ignores `zen/NativeMessagingHosts`),
    /// so one manifest serves Zen, Firefox, Developer Edition, and Nightly.
    static let nativeHostsDirectory = "Mozilla/NativeMessagingHosts"
}

/// The JSON a browser reads to find and authorize the bridge executable.
struct NativeHostManifest: Codable, Equatable, Sendable {
    var name: String
    var description: String
    var path: String
    var type: String
    var allowedExtensions: [String]

    enum CodingKeys: String, CodingKey {
        case name
        case description
        case path
        case type
        case allowedExtensions = "allowed_extensions"
    }

    static func focusBar(bridgePath: String) -> NativeHostManifest {
        NativeHostManifest(
            name: BrowserBridgeConstants.nativeHostName,
            description: "FocusBar browser bridge",
            path: bridgePath,
            type: "stdio",
            allowedExtensions: [BrowserBridgeConstants.firefoxExtensionID]
        )
    }
}

/// The installable extension packages built into this copy of FocusBar by
/// `scripts/bundle-firefox-extension.sh`.
struct ExtensionPackages: Equatable, Sendable {
    /// Mozilla-signed; Zen and Firefox both install it. Present only when the
    /// build had a signed package matching the extension source.
    var signed: URL?
    /// Zen installs it after the user allows unsigned add-ons.
    var unsigned: URL?

    static var bundled: ExtensionPackages {
        ExtensionPackages(
            signed: Bundle.main.url(forResource: "FocusBarBrowserGuard-signed", withExtension: "xpi"),
            unsigned: Bundle.main.url(forResource: "FocusBarBrowserGuard", withExtension: "xpi")
        )
    }
}

/// Sets up Zen/Firefox for the FocusBar extension: writes the native-messaging
/// manifest that lets the extension launch `FocusBarBrowserBridge`, and opens
/// the extension package in the browser so the user can add it. It writes only
/// `com.kanharithsok.focusbar.json` in the shared Mozilla folder, only when the
/// user asks, and never changes browser settings.
@MainActor
@Observable
final class BrowserExtensionInstaller {
    typealias PackageOpener = @Sendable (_ package: URL, _ application: URL) async throws -> Void

    enum ManifestStatus: Equatable, Sendable {
        case missing
        /// Ours, pointing at this copy of FocusBar.
        case current
        /// Ours, but pointing at a moved or different copy of FocusBar.
        case outdated
    }

    private(set) var status: ManifestStatus = .missing
    private(set) var lastError: String?
    private(set) var lastAction: String?

    @ObservationIgnored private let applicationSupportURL: URL
    @ObservationIgnored let bridgeExecutableURL: URL
    @ObservationIgnored let extensionFolderURL: URL?
    @ObservationIgnored let packages: ExtensionPackages
    /// The extension version this copy of FocusBar ships.
    @ObservationIgnored let bundledExtensionVersion: String?
    @ObservationIgnored private let applicationURL: (GeckoBrowser) -> URL?
    @ObservationIgnored private let openPackage: PackageOpener
    @ObservationIgnored private(set) var pendingOpen: Task<Void, Never>?

    static var manifestFileName: String {
        "\(BrowserBridgeConstants.nativeHostName).json"
    }

    init(
        applicationSupportURL: URL = FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true),
        bridgeExecutableURL: URL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS", isDirectory: true)
            .appendingPathComponent(BrowserBridgeConstants.bridgeExecutableName),
        extensionFolderURL: URL? = Bundle.main.url(
            forResource: "FocusBarFirefoxExtension",
            withExtension: nil
        ),
        packages: ExtensionPackages = .bundled,
        applicationURL: @escaping (GeckoBrowser) -> URL? = BrowserExtensionInstaller.applicationURL,
        openPackage: @escaping PackageOpener = { package, application in
            try await BrowserExtensionInstaller.openPackage(package, withApplicationAt: application)
        }
    ) {
        self.applicationSupportURL = applicationSupportURL
        self.bridgeExecutableURL = bridgeExecutableURL
        self.extensionFolderURL = extensionFolderURL
        self.packages = packages
        self.bundledExtensionVersion = Self.extensionVersion(in: extensionFolderURL)
        self.applicationURL = applicationURL
        self.openPackage = openPackage
        refresh()
    }

    var installedBrowsers: [GeckoBrowser] {
        GeckoBrowsers.all.filter { applicationURL($0) != nil }
    }

    var hasSignedPackage: Bool {
        packages.signed != nil
    }

    /// The package to install in `browser`: the Mozilla-signed one when this
    /// build has it, otherwise the unsigned one if the browser accepts it.
    func package(for browser: GeckoBrowser) -> (url: URL, isSigned: Bool)? {
        if let signed = packages.signed {
            return (signed, true)
        }
        if browser.acceptsUnsignedPackages, let unsigned = packages.unsigned {
            return (unsigned, false)
        }
        return nil
    }

    func canAddExtension(to browser: GeckoBrowser) -> Bool {
        package(for: browser) != nil
    }

    /// True when the connected extension is older than the one FocusBar ships.
    func extensionNeedsUpdate(installedVersion: String?) -> Bool {
        guard let bundledExtensionVersion,
              let installedVersion,
              !installedVersion.isEmpty
        else {
            return false
        }
        return bundledExtensionVersion.compare(installedVersion, options: .numeric) == .orderedDescending
    }

    /// Connects `browser` and opens the extension package in it; the browser
    /// then asks the user to add the extension. Returns false and sets
    /// `lastError` when FocusBar can't offer a package the browser accepts.
    @discardableResult
    func addExtension(to browser: GeckoBrowser) -> Bool {
        guard let appURL = applicationURL(browser) else {
            lastAction = nil
            lastError = "\(browser.displayName) isn't installed."
            return false
        }
        guard let package = package(for: browser) else {
            lastAction = nil
            lastError = "\(browser.displayName) installs only extensions signed by Mozilla, and this copy of FocusBar doesn't include one yet. Use Load temporarily instead."
            return false
        }
        guard install() else { return false }

        let name = browser.displayName
        lastAction = package.isSigned
            ? "\(name) is asking to add FocusBar Browser Guard. Click Add. To block in private windows too, allow it to run in private windows."
            : "\(name) is asking to add FocusBar Browser Guard. If \(name) says it couldn't be verified, allow unsigned add-ons as described below, then click Add to \(name) again."

        let opener = openPackage
        pendingOpen = Task { [weak self] in
            do {
                try await opener(package.url, appURL)
            } catch {
                self?.lastAction = nil
                self?.lastError = "Couldn't open \(name): \(error.localizedDescription)"
            }
        }
        return true
    }

    /// The extension's manifest.json inside this copy of FocusBar, for loading
    /// it from about:debugging.
    var temporaryAddOnManifestURL: URL? {
        extensionFolderURL?.appendingPathComponent("manifest.json")
    }

    /// Connects every installed Zen/Firefox for loading the extension as a
    /// temporary add-on, which the browser removes when it quits. The caller
    /// puts `temporaryAddOnManifestURL` on the clipboard.
    @discardableResult
    func prepareTemporaryInstall() -> Bool {
        guard temporaryAddOnManifestURL != nil else {
            lastAction = nil
            lastError = "This copy of FocusBar doesn't include the browser extension files."
            return false
        }
        guard install() else { return false }
        lastAction = "Copied the extension's location. In Zen or Firefox, open about:debugging#/runtime/this-firefox, choose Load Temporary Add-on…, press ⌘⇧G, paste, and press Return. Repeat after the browser restarts."
        return true
    }

    /// True when FocusBar's manifest exists.
    var isConfigured: Bool {
        status != .missing
    }

    var manifestURL: URL {
        applicationSupportURL
            .appendingPathComponent(GeckoBrowsers.nativeHostsDirectory, isDirectory: true)
            .appendingPathComponent(Self.manifestFileName)
    }

    func refresh() {
        status = readStatus()
    }

    /// Writes the manifest when Zen or Firefox is installed. Returns false and
    /// sets `lastError` when it couldn't.
    @discardableResult
    func install() -> Bool {
        lastError = nil
        lastAction = nil

        guard FileManager.default.isExecutableFile(atPath: bridgeExecutableURL.path) else {
            lastError = "This copy of FocusBar is missing its browser bridge. Reinstall FocusBar."
            return false
        }

        let browsers = installedBrowsers
        guard !browsers.isEmpty else {
            lastError = "Install Zen or Firefox first, then try again."
            refresh()
            return false
        }

        do {
            try writeManifest()
        } catch {
            lastError = "Couldn't set up Zen/Firefox: \(error.localizedDescription)"
            refresh()
            return false
        }
        refresh()
        let names = browsers.map(\.displayName).joined(separator: " and ")
        lastAction = "Connected FocusBar to \(names)."
        return true
    }

    /// Points an existing FocusBar manifest at this copy of the app after it
    /// moved. Never creates a manifest the user didn't ask for.
    func repairOutdatedManifests() {
        guard FileManager.default.isExecutableFile(atPath: bridgeExecutableURL.path),
              let manifest = readManifest(at: manifestURL),
              manifest.name == BrowserBridgeConstants.nativeHostName,
              manifest != .focusBar(bridgePath: bridgeExecutableURL.path)
        else {
            refresh()
            return
        }
        try? writeManifest()
        refresh()
    }

    /// Removes FocusBar's manifest. Leaves every other file alone, including
    /// a same-named file that isn't FocusBar's.
    func remove() {
        lastError = nil
        lastAction = nil
        if let manifest = readManifest(at: manifestURL),
           manifest.name == BrowserBridgeConstants.nativeHostName {
            do {
                try FileManager.default.removeItem(at: manifestURL)
            } catch {
                lastError = "Couldn't remove the Zen/Firefox connection: \(error.localizedDescription)"
            }
        }
        refresh()
        if lastError == nil {
            lastAction = "Disconnected FocusBar from Zen and Firefox."
        }
    }

    func clearError() {
        lastError = nil
    }

    nonisolated static func applicationURL(for browser: GeckoBrowser) -> URL? {
        for bundleID in browser.bundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return url
            }
        }
        return nil
    }

    /// Opens the package with the browser, which shows its own
    /// "Add FocusBar Browser Guard?" prompt.
    nonisolated static func openPackage(_ package: URL, withApplicationAt application: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open([package], withApplicationAt: application, configuration: configuration)
    }

    nonisolated static func extensionVersion(in folder: URL?) -> String? {
        guard let folder,
              let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return object["version"] as? String
    }

    // MARK: - Private

    private func readStatus() -> ManifestStatus {
        let url = manifestURL
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        // An unreadable file with FocusBar's name is a damaged FocusBar
        // manifest; a readable one naming another host isn't ours.
        guard let manifest = readManifest(at: url) else { return .outdated }
        guard manifest.name == BrowserBridgeConstants.nativeHostName else { return .missing }
        return manifest == .focusBar(bridgePath: bridgeExecutableURL.path) ? .current : .outdated
    }

    private func readManifest(at url: URL) -> NativeHostManifest? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NativeHostManifest.self, from: data)
    }

    private func writeManifest() throws {
        let url = manifestURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(NativeHostManifest.focusBar(bridgePath: bridgeExecutableURL.path))
        try data.write(to: url, options: .atomic)
    }
}

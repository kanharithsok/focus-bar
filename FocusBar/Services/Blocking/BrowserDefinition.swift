import AppKit
import Foundation

struct BrowserDefinition: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let bundleID: String
    let urlScript: String
    let redirectScript: String
}

enum SupportedBrowsers {
    static let safari = BrowserDefinition(
        id: "safari",
        displayName: "Safari",
        bundleID: "com.apple.Safari",
        urlScript: """
        if application "Safari" is not running then return ""
        tell application "Safari"
            if (count of windows) is 0 then return ""
            return URL of current tab of front window
        end tell
        """,
        redirectScript: """
        on run argv
            set blockedURL to item 1 of argv
            tell application "Safari"
                if (count of windows) is 0 then return "no-window"
                set URL of current tab of front window to blockedURL
            end tell
            return "ok"
        end run
        """
    )

    static let chrome = BrowserDefinition(
        id: "chrome",
        displayName: "Google Chrome",
        bundleID: "com.google.Chrome",
        urlScript: """
        if application "Google Chrome" is not running then return ""
        tell application "Google Chrome"
            if (count of windows) is 0 then return ""
            return URL of active tab of front window
        end tell
        """,
        redirectScript: """
        on run argv
            set blockedURL to item 1 of argv
            tell application "Google Chrome"
                if (count of windows) is 0 then return "no-window"
                set URL of active tab of front window to blockedURL
            end tell
            return "ok"
        end run
        """
    )

    /// Chromium-based browsers that ship Chrome's AppleScript dictionary
    /// (`active tab of front window`, `URL`). The scripts address the app by
    /// bundle identifier so display names never reach AppleScript source.
    static func chromium(id: String, displayName: String, bundleID: String) -> BrowserDefinition {
        BrowserDefinition(
            id: id,
            displayName: displayName,
            bundleID: bundleID,
            urlScript: """
            if application id "\(bundleID)" is not running then return ""
            tell application id "\(bundleID)"
                if (count of windows) is 0 then return ""
                return URL of active tab of front window
            end tell
            """,
            redirectScript: """
            on run argv
                set blockedURL to item 1 of argv
                tell application id "\(bundleID)"
                    if (count of windows) is 0 then return "no-window"
                    set URL of active tab of front window to blockedURL
                end tell
                return "ok"
            end run
            """
        )
    }

    static let brave = chromium(id: "brave", displayName: "Brave", bundleID: "com.brave.Browser")
    static let edge = chromium(id: "edge", displayName: "Microsoft Edge", bundleID: "com.microsoft.edgemac")
    static let arc = chromium(id: "arc", displayName: "Arc", bundleID: "company.thebrowser.Browser")
    static let vivaldi = chromium(id: "vivaldi", displayName: "Vivaldi", bundleID: "com.vivaldi.Vivaldi")
    static let helium = chromium(id: "helium", displayName: "Helium", bundleID: "net.imput.helium")

    /// Only browsers whose scripting behavior has been deliberately implemented.
    /// Zen and Firefox have no tab scripting; they use the FocusBar extension.
    static let all: [BrowserDefinition] = [safari, chrome, brave, edge, arc, vivaldi, helium]

    static func browser(for bundleID: String?) -> BrowserDefinition? {
        guard let bundleID else { return nil }
        return all.first { $0.bundleID == bundleID }
    }

    /// Display names of supported browsers installed on this Mac, falling back
    /// to Safari when LaunchServices reports none.
    @MainActor
    static func installedDisplayNames(
        isInstalled: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    ) -> [String] {
        let names = all.filter { isInstalled($0.bundleID) }.map(\.displayName)
        return names.isEmpty ? [safari.displayName] : names
    }
}

enum BrowserAutomationPermission: String, Equatable, Sendable {
    case unknown
    case granted
    case denied
    case timedOut

    var displayName: String {
        switch self {
        case .unknown: return "Not checked"
        case .granted: return "Allowed"
        case .denied: return "Denied"
        case .timedOut: return "No response"
        }
    }
}

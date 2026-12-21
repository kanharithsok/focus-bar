import AppKit
import Foundation
import Observation

/// Outcome of asking running Zen/Firefox instances to quit and reopen.
struct MozillaRestartResult: Equatable, Sendable {
    var restarted: [String] = []
    var errors: [String] = []
}

/// The browser side of `MozillaBrowserRestarter`, separated so the restart
/// decision can be unit-tested without quitting real browsers.
@MainActor
protocol MozillaBrowserControlling: AnyObject {
    func restartRunningBrowsers(skipping bundleIDs: Set<String>) async -> MozillaRestartResult
}

/// Clears Zen/Firefox's browser-internal DNS, page, and connection caches by
/// asking a running Mozilla browser to quit and reopening it. This is opt-in:
/// quitting a browser is disruptive and FocusBar only sends a normal quit
/// request. It never force-terminates.
///
/// A restart happens only when the marked /etc/hosts section actually appears
/// or disappears relative to the state the browsers last started with, so
/// sessions that never applied a hosts block (breaks with blocking off,
/// suspended breaks, presets without websites) don't restart anything.
/// Browsers whose FocusBar extension is connected are skipped: the extension
/// blocks navigations directly and makes the restart unnecessary.
@MainActor
@Observable
final class MozillaBrowserRestarter {
    static let bundleIDs = [
        "app.zen-browser.zen",
        "org.mozilla.firefox"
    ]

    private(set) var lastError: String?
    private(set) var lastAction: String?

    @ObservationIgnored private let readHostsBlocked: () -> Bool?
    @ObservationIgnored private let browsers: MozillaBrowserControlling
    @ObservationIgnored private let pollInterval: TimeInterval
    @ObservationIgnored private let waitTimeout: TimeInterval
    @ObservationIgnored private var waitTask: Task<Void, Never>?
    /// Hosts block state the running browsers last saw at (re)start. `nil`
    /// means unknown, which treats the next observed state as a change.
    @ObservationIgnored private var browsersStartedBlocked: Bool?

    /// Bundle identifiers whose FocusBar browser extension is connected.
    @ObservationIgnored var extensionConnectedBundleIDs: () -> Set<String> = { [] }

    init(
        readHostsBlocked: @escaping () -> Bool? = MozillaBrowserRestarter.systemHostsIsBlocked,
        browsers: MozillaBrowserControlling? = nil,
        pollInterval: TimeInterval = 0.2,
        waitTimeout: TimeInterval = 8
    ) {
        self.readHostsBlocked = readHostsBlocked
        self.browsers = browsers ?? SystemMozillaBrowserControl()
        self.pollInterval = pollInterval
        self.waitTimeout = waitTimeout
        // Browsers already running at launch were started with the current
        // hosts state (for example, a block still present after a relaunch).
        self.browsersStartedBlocked = readHostsBlocked()
    }

    /// Waits briefly for the hosts block to change after a session starts,
    /// ends, or changes its blocking, then restarts running Zen/Firefox once.
    /// Does nothing if the block state doesn't change.
    func restartIfBlockStateChanges() {
        waitTask?.cancel()
        lastError = nil
        lastAction = nil

        waitTask = Task { [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(self.waitTimeout)

            while !Task.isCancelled {
                if let blocked = self.readHostsBlocked(),
                   blocked != self.browsersStartedBlocked {
                    self.browsersStartedBlocked = blocked
                    await self.restartRunningBrowsers()
                    return
                }
                guard Date() < deadline else { return }
                try? await Task.sleep(nanoseconds: UInt64(self.pollInterval * 1_000_000_000))
            }
        }
    }

    func restartNow() {
        waitTask?.cancel()
        lastError = nil
        lastAction = nil
        waitTask = Task { [weak self] in
            guard let self else { return }
            self.browsersStartedBlocked = self.readHostsBlocked()
            await self.restartRunningBrowsers()
        }
    }

    /// Completes when any pending wait or restart finishes. Used by tests.
    func waitForPendingWork() async {
        await waitTask?.value
    }

    func clearError() {
        lastError = nil
    }

    private func restartRunningBrowsers() async {
        let result = await browsers.restartRunningBrowsers(
            skipping: extensionConnectedBundleIDs()
        )
        if let error = result.errors.last {
            lastError = error
        }
        if !result.restarted.isEmpty {
            lastAction = "Restarted \(result.restarted.joined(separator: " and "))."
        }
    }

    nonisolated static func systemHostsIsBlocked() -> Bool? {
        let url = URL(fileURLWithPath: "/private/etc/hosts")
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return HostsFileBlocks.containsBlock(content)
    }
}

/// Quits running Zen/Firefox with a normal quit request and reopens them.
@MainActor
final class SystemMozillaBrowserControl: MozillaBrowserControlling {
    func restartRunningBrowsers(skipping bundleIDs: Set<String>) async -> MozillaRestartResult {
        var result = MozillaRestartResult()

        for bundleID in MozillaBrowserRestarter.bundleIDs where !bundleIDs.contains(bundleID) {
            guard let app = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleID)
                .first
            else {
                continue
            }

            let displayName = app.localizedName ?? bundleID
            guard let url = app.bundleURL
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            else {
                result.errors.append("Couldn't find \(displayName) to reopen it.")
                continue
            }

            guard app.terminate() else {
                result.errors.append("Couldn't ask \(displayName) to quit. Quit it manually to clear the browser cache.")
                continue
            }

            if await waitForTermination(app) {
                if let error = await launch(url: url) {
                    result.errors.append("Couldn't reopen \(displayName): \(error)")
                } else {
                    result.restarted.append(displayName)
                }
            } else {
                result.errors.append("\(displayName) didn't quit in time. Quit it manually to clear the browser cache.")
            }
        }

        return result
    }

    private func waitForTermination(_ app: NSRunningApplication) async -> Bool {
        for _ in 0..<50 {
            if app.isTerminated {
                return true
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return app.isTerminated
    }

    private func launch(url: URL) async -> String? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false

        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(
                at: url,
                configuration: configuration
            ) { _, error in
                continuation.resume(returning: error?.localizedDescription)
            }
        }
    }
}

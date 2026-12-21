import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class BlockingEngine {
    struct Status: Equatable {
        var isActive = false
        var appBlockingEnabled = false
        var websiteBlockingEnabled = false
        var extensionBlockingEnabled = false
        var systemBlockingConfigured = false
        var systemHostnameCount = 0
        var suspended = false
        var appCount = 0
        var domainCount = 0
        var browserPermission: BrowserAutomationPermission = .unknown
        var browserNames: [String] = []
        var notes: [String] = []
    }

    private(set) var status = Status()
    private(set) var lastError: String?

    @ObservationIgnored private let attemptStore: BlockedAttemptStore
    @ObservationIgnored private let notifications: NotificationService
    @ObservationIgnored private let appBlocker: AppBlocker
    @ObservationIgnored private let browserBlocker: BrowserBlocker
    @ObservationIgnored private let systemBlocking: SystemBlockingClient
    @ObservationIgnored private let extensionBridge: BrowserExtensionBridge
    @ObservationIgnored private var extensionDomains: [String] = []
    @ObservationIgnored private var extensionDedup = BlockedAttemptDeduplicator(cooldown: 60)

    /// Called after every start, stop, or reconfiguration, once the blockers
    /// and the system helper have been told the new state.
    @ObservationIgnored var onConfigurationChanged: (() -> Void)?
    /// Plays a named system sound. Replaceable so tests stay silent.
    @ObservationIgnored var playSound: (String) -> Void = { NSSound(named: $0)?.play() }

    @ObservationIgnored private var currentSession: ActiveSession?
    @ObservationIgnored private var currentSettings: AppSettings?
    @ObservationIgnored private var currentPreset: BlocklistPreset?
    @ObservationIgnored private var websiteBlockerConfigured = false

    /// Both blockers share the same protocol and can be replaced independently.
    var registeredBlockers: [any Blocker] {
        [appBlocker, browserBlocker]
    }

    init(
        attemptStore: BlockedAttemptStore,
        notifications: NotificationService,
        systemBlocking: SystemBlockingClient,
        extensionBridge: BrowserExtensionBridge
    ) {
        self.attemptStore = attemptStore
        self.notifications = notifications
        self.systemBlocking = systemBlocking
        self.extensionBridge = extensionBridge
        self.appBlocker = AppBlocker()
        self.browserBlocker = BrowserBlocker()

        appBlocker.onBlocked = { [weak self] event in
            self?.handleBlocked(event)
        }
        browserBlocker.onBlocked = { [weak self] event in
            self?.handleBlocked(event)
        }
        browserBlocker.onPermissionChanged = { [weak self] permission in
            guard let self else { return }
            self.status.browserPermission = permission
            if self.status.isActive, self.websiteBlockerConfigured {
                self.status.websiteBlockingEnabled = permission != .denied && permission != .timedOut
            }
        }
        browserBlocker.onRedirectFailure = { [weak self] message in
            self?.handleBrowserFailure(message)
        }
        extensionBridge.onBlocked = { [weak self] host, browserName in
            self?.handleExtensionBlocked(host: host, browserName: browserName)
        }
    }

    func start(
        session: ActiveSession,
        preset: BlocklistPreset?,
        settings: AppSettings
    ) {
        currentSession = session
        currentPreset = preset
        currentSettings = settings
        lastError = nil
        applyConfiguration()
    }

    func stop() {
        appBlocker.stop()
        browserBlocker.stop()
        systemBlocking.stop()
        publishExtensionState(active: false, domains: [], session: nil)
        currentSession = nil
        currentSettings = nil
        currentPreset = nil
        websiteBlockerConfigured = false
        status = Status(
            browserPermission: browserBlocker.permission,
            browserNames: SupportedBrowsers.installedDisplayNames()
        )
        lastError = nil
        onConfigurationChanged?()
    }

    func setSuspended(_ suspended: Bool) {
        guard var session = currentSession else { return }
        session.blockingSuspended = suspended
        currentSession = session
        applyConfiguration()
    }

    func settingsDidChange(_ settings: AppSettings) {
        guard let session = currentSession else { return }
        currentSettings = settings
        currentPreset = settings.presets.first { $0.id == session.blocklistPresetID }
        applyConfiguration()
    }

    func retryBrowserPermission() {
        browserBlocker.retryPermissionCheck()
        status.browserPermission = browserBlocker.permission
    }

    func clearError() {
        lastError = nil
    }

    private func applyConfiguration() {
        appBlocker.stop()
        browserBlocker.stop()

        guard let session = currentSession, let settings = currentSettings else {
            systemBlocking.stop()
            publishExtensionState(active: false, domains: [], session: nil)
            status = Status()
            onConfigurationChanged?()
            return
        }

        let blockedPageURL = Bundle.main.url(forResource: "blocked", withExtension: "html")
        let plan = BlockingPlan.make(
            session: session,
            preset: currentPreset,
            settings: settings,
            blockedPageAvailable: blockedPageURL != nil
        )

        let domains = currentPreset?.normalizedWebsiteDomains ?? []
        let apps = currentPreset?.apps ?? []

        let configuration = BlockerConfiguration(
            sessionID: session.id,
            websiteDomains: domains,
            appBundleIDs: apps.map(\.bundleID),
            appAction: settings.appBlockingAction,
            blockedPageURL: blockedPageURL
        )

        websiteBlockerConfigured = plan.websiteBlockingEnabled

        if plan.appBlockingEnabled {
            appBlocker.start(configuration: configuration)
        }
        if plan.websiteBlockingEnabled {
            browserBlocker.start(configuration: configuration)
        }
        if plan.systemWebsiteBlockingEnabled {
            systemBlocking.start(
                sessionID: session.id,
                hostnames: HostsBlocklistExpander.expand(domains: domains)
            )
        } else {
            systemBlocking.stop()
        }
        publishExtensionState(
            active: plan.extensionBlockingEnabled,
            domains: domains,
            session: session
        )

        let permission = browserBlocker.permission
        status = Status(
            isActive: true,
            appBlockingEnabled: plan.appBlockingEnabled,
            websiteBlockingEnabled: plan.websiteBlockingEnabled
                && permission != .denied
                && permission != .timedOut,
            extensionBlockingEnabled: plan.extensionBlockingEnabled,
            systemBlockingConfigured: plan.systemWebsiteBlockingEnabled,
            systemHostnameCount: plan.systemHostnameCount,
            suspended: plan.suspended,
            appCount: plan.appCount,
            domainCount: plan.domainCount,
            browserPermission: permission,
            browserNames: SupportedBrowsers.installedDisplayNames(),
            notes: plan.notes
        )
        onConfigurationChanged?()
    }

    private func publishExtensionState(active: Bool, domains: [String], session: ActiveSession?) {
        let effectiveDomains = active ? domains : []
        if effectiveDomains != extensionDomains {
            extensionDedup.resetAll()
        }
        extensionDomains = effectiveDomains
        extensionBridge.publish(
            active
                ? .state(
                    active: true,
                    domains: domains,
                    sessionID: session?.id,
                    endsAt: session?.endDate
                )
                : .inactive
        )
    }

    /// Records a navigation the Zen/Firefox extension blocked. The report
    /// comes from another process, so only a valid hostname that matches the
    /// current blocklist is recorded.
    private func handleExtensionBlocked(host: String, browserName: String) {
        guard currentSession != nil, !extensionDomains.isEmpty else { return }
        let normalized = HostnameMatcher.normalize(host)
        guard HostsHostnameValidator.sanitize(normalized) != nil,
              HostnameMatcher.matches(host: normalized, blockedDomains: extensionDomains),
              extensionDedup.shouldRecord(key: browserName, value: normalized, at: Date())
        else {
            return
        }

        handleBlocked(
            BlockedEvent(
                kind: .website,
                identifier: normalized,
                displayName: normalized,
                browserName: browserName,
                detail: "The FocusBar browser extension redirected this navigation to its blocked page."
            )
        )
    }

    private func handleBlocked(_ event: BlockedEvent) {
        guard let session = currentSession else { return }

        let attempt = BlockedAttempt(
            timestamp: Date(),
            sessionID: session.id,
            kind: event.kind,
            identifier: event.identifier,
            displayName: event.displayName,
            browserName: event.browserName,
            actionDetail: event.detail
        )
        Task {
            await attemptStore.record(attempt)
        }

        if event.notify, currentSettings?.notificationsEnabled == true {
            notifications.notify(
                title: "FocusBar blocked an attempt",
                body: event.detail ?? event.displayName
            )
        } else {
            playSound("Tink")
        }
    }

    private func handleBrowserFailure(_ message: String) {
        lastError = message
        if currentSettings?.notificationsEnabled == true {
            notifications.notify(title: "FocusBar browser guard", body: message)
        } else {
            playSound("Basso")
        }
    }
}

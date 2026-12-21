import Darwin
import XCTest
@testable import FocusBar

// MARK: - Helpers

/// Thread-safe event collector for the socket server's background queue.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [BrowserBridgeServer.Event] = []

    func append(_ event: BrowserBridgeServer.Event) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    var all: [BrowserBridgeServer.Event] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }

    func waitFor(
        timeout: TimeInterval = 5,
        _ predicate: (BrowserBridgeServer.Event) -> Bool
    ) -> BrowserBridgeServer.Event? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let match = all.first(where: predicate) {
                return match
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return all.first(where: predicate)
    }
}

/// Short socket paths: sun_path holds at most 103 bytes.
private func makeSocketURL() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("fb-\(UUID().uuidString.prefix(8)).sock")
}

/// A raw client standing in for FocusBarBrowserBridge.
private final class LineClient {
    let fd: Int32
    private var buffer = LineMessageBuffer()
    private var pending: [Data] = []

    init(path: String) throws {
        fd = try UnixSocket.connect(path: path)
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit {
        close(fd)
    }

    func send(_ message: BrowserBridgeMessage) throws {
        XCTAssertTrue(UnixSocket.writeAll(fd, LineMessageBuffer.frame(try message.encoded())))
    }

    func receive() throws -> BrowserBridgeMessage? {
        while pending.isEmpty {
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { return nil }
            pending.append(contentsOf: try buffer.append(Data(chunk[0..<count])))
        }
        return try BrowserBridgeMessage.decode(pending.removeFirst())
    }
}

// MARK: - Helper client requirement

final class HelperClientRequirementTests: XCTestCase {
    func testRequirementPinsTeamAndBothAppIdentifiers() throws {
        let requirement = try XCTUnwrap(HelperClientRequirement.make(teamIdentifier: "ABCDE12345"))
        XCTAssertTrue(requirement.contains("identifier \"com.kanharithsok.FocusBar\""))
        XCTAssertTrue(requirement.contains("identifier \"com.kanharithsok.FocusBar.debug\""))
        XCTAssertTrue(requirement.contains("anchor apple generic"))
        XCTAssertTrue(requirement.contains("certificate leaf[subject.OU] = \"ABCDE12345\""))
    }

    func testMissingTeamFailsClosed() {
        // An ad-hoc or unsigned helper must refuse every client rather than
        // accept any Apple-issued certificate.
        XCTAssertNil(HelperClientRequirement.make(teamIdentifier: nil))
    }

    func testMalformedTeamFailsClosed() {
        XCTAssertNil(HelperClientRequirement.make(teamIdentifier: ""))
        XCTAssertNil(HelperClientRequirement.make(teamIdentifier: "abcde12345"))
        XCTAssertNil(HelperClientRequirement.make(teamIdentifier: "ABCDE1234"))
        XCTAssertNil(HelperClientRequirement.make(teamIdentifier: "ABC\" or 1=1"))
    }
}

// MARK: - Protocol

final class BrowserBridgeProtocolTests: XCTestCase {
    func testNativeFramingRoundTrip() throws {
        let payload = try BrowserBridgeMessage(type: .blocked, host: "youtube.com").encoded()
        let frame = try NativeMessageFraming.frame(payload)

        XCTAssertEqual(frame.count, payload.count + 4)
        XCTAssertEqual(try NativeMessageFraming.payloadLength(header: frame.prefix(4)), payload.count)
        XCTAssertEqual(
            try BrowserBridgeMessage.decode(frame.dropFirst(4)),
            BrowserBridgeMessage(type: .blocked, host: "youtube.com")
        )
    }

    func testNativeFramingUsesLittleEndianLength() throws {
        XCTAssertEqual(try NativeMessageFraming.payloadLength(header: Data([0x10, 0x01, 0, 0])), 272)
    }

    func testOversizedNativeMessagesAreRejected() {
        XCTAssertThrowsError(try NativeMessageFraming.payloadLength(header: Data([0xFF, 0xFF, 0xFF, 0x7F])))
        XCTAssertThrowsError(
            try NativeMessageFraming.frame(Data(count: BrowserBridgeConstants.maximumMessageBytes + 1))
        )
    }

    func testLineBufferHandlesPartialAndMultipleLines() throws {
        var buffer = LineMessageBuffer()
        XCTAssertEqual(try buffer.append(Data("{\"a\":".utf8)), [])
        let lines = try buffer.append(Data("1}\n\n{\"b\":2}\n{\"c\"".utf8))
        XCTAssertEqual(lines.map { String(decoding: $0, as: UTF8.self) }, ["{\"a\":1}", "{\"b\":2}"])
        XCTAssertEqual(try buffer.append(Data(":3}\n".utf8)).count, 1)
    }

    func testLineBufferRejectsRunawayLines() {
        var buffer = LineMessageBuffer()
        XCTAssertThrowsError(
            try buffer.append(Data(repeating: 0x61, count: BrowserBridgeConstants.maximumMessageBytes + 1))
        )
    }

    func testStateMessageCarriesDomainsOnlyWhileActive() {
        let sessionID = UUID()
        let end = Date(timeIntervalSince1970: 1_800_000_000.5)
        let active = BrowserBridgeMessage.state(
            active: true,
            domains: ["youtube.com"],
            sessionID: sessionID,
            endsAt: end
        )
        XCTAssertEqual(active.domains, ["youtube.com"])
        XCTAssertEqual(active.sessionID, sessionID.uuidString)
        XCTAssertEqual(active.endsAt, 1_800_000_000_500)

        let inactive = BrowserBridgeMessage.state(active: false, domains: ["youtube.com"], sessionID: sessionID)
        XCTAssertEqual(inactive.domains, [])
        XCTAssertNil(inactive.sessionID)
    }

    func testUnknownMessageTypeFailsToDecode() {
        XCTAssertThrowsError(try BrowserBridgeMessage.decode(Data("{\"type\":\"exec\"}".utf8)))
    }
}

// MARK: - Socket server

final class BrowserBridgeServerTests: XCTestCase {
    func testDeliversStateHelloAndBlockedReports() throws {
        let url = makeSocketURL()
        let log = EventLog()
        let server = BrowserBridgeServer(socketURL: url) { log.append($0) }
        try server.start()
        defer { server.stop() }

        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        let client = try LineClient(path: url.path)
        XCTAssertEqual(try client.receive(), .inactive, "New bridges get the current state immediately")

        try client.send(BrowserBridgeMessage(type: .hello, browser: "Zen", browserBundleID: "app.zen-browser.zen"))
        let hello = log.waitFor {
            if case .hello = $0 { return true }
            return false
        }
        guard case .hello(_, let message)? = hello else { return XCTFail("Expected hello") }
        XCTAssertEqual(message.browser, "Zen")

        let state = BrowserBridgeMessage.state(active: true, domains: ["youtube.com"], sessionID: UUID())
        server.publish(state)
        XCTAssertEqual(try client.receive(), state)

        try client.send(BrowserBridgeMessage(type: .blocked, host: "youtube.com"))
        XCTAssertNotNil(log.waitFor { $0 == .blocked(clientID: 1, host: "youtube.com") })
    }

    func testReportsDisconnects() throws {
        let url = makeSocketURL()
        let log = EventLog()
        let server = BrowserBridgeServer(socketURL: url) { log.append($0) }
        try server.start()
        defer { server.stop() }

        var client: LineClient? = try LineClient(path: url.path)
        _ = try client?.receive()
        XCTAssertNotNil(log.waitFor { $0 == .connected(clientID: 1) })
        client = nil
        XCTAssertNotNil(log.waitFor { $0 == .disconnected(clientID: 1) })
    }

    func testReplacesStaleSocketButNotALiveOne() throws {
        let url = makeSocketURL()

        // A stale socket left by a FocusBar that crashed.
        let stale = try UnixSocket.makeSocket()
        var address = try UnixSocket.makeAddress(path: url.path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(stale, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        close(stale)

        let first = BrowserBridgeServer(socketURL: url) { _ in }
        XCTAssertNoThrow(try first.start())
        defer { first.stop() }

        let second = BrowserBridgeServer(socketURL: url) { _ in }
        XCTAssertThrowsError(try second.start()) { error in
            XCTAssertEqual(error as? BrowserBridgeServer.ServerError, .alreadyServed)
        }
    }

    func testRefusesToDeleteANonSocketFile() throws {
        let url = makeSocketURL()
        try Data("keep me".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let server = BrowserBridgeServer(socketURL: url) { _ in }
        XCTAssertThrowsError(try server.start()) { error in
            XCTAssertEqual(error as? BrowserBridgeServer.ServerError, .notASocket)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "keep me")
    }

    func testStopRemovesTheSocketFile() throws {
        let url = makeSocketURL()
        let server = BrowserBridgeServer(socketURL: url) { _ in }
        try server.start()
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}

// MARK: - Bridge executable end to end

/// Launches the embedded FocusBarBrowserBridge the way Zen/Firefox would and
/// checks both directions plus fail-open behavior.
final class BrowserBridgeExecutableTests: XCTestCase {
    private final class FrameReader: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        func next(timeout: TimeInterval = 5) -> BrowserBridgeMessage? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                lock.lock()
                if data.count >= 4,
                   let length = try? NativeMessageFraming.payloadLength(header: data.prefix(4)),
                   data.count >= 4 + length {
                    let payload = data.subdata(in: data.startIndex + 4 ..< data.startIndex + 4 + length)
                    data.removeSubrange(data.startIndex ..< data.startIndex + 4 + length)
                    lock.unlock()
                    return try? BrowserBridgeMessage.decode(payload)
                }
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.01)
            }
            return nil
        }

        func waitFor(
            timeout: TimeInterval = 5,
            _ predicate: (BrowserBridgeMessage) -> Bool
        ) -> BrowserBridgeMessage? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                guard let message = next(timeout: deadline.timeIntervalSinceNow) else { return nil }
                if predicate(message) { return message }
            }
            return nil
        }
    }

    func testBridgeRelaysBothWaysAndFailsOpen() throws {
        let bridgeURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/FocusBarBrowserBridge")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: bridgeURL.path),
            "The test host doesn't embed FocusBarBrowserBridge"
        )

        let socketURL = makeSocketURL()
        let log = EventLog()
        let server = BrowserBridgeServer(socketURL: socketURL) { log.append($0) }
        try server.start()

        let process = Process()
        process.executableURL = bridgeURL
        process.arguments = ["/path/to/manifest.json", BrowserBridgeConstants.firefoxExtensionID]
        process.environment = ["FOCUSBAR_BRIDGE_SOCKET": socketURL.path]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        let reader = FrameReader()
        output.fileHandleForReading.readabilityHandler = { handle in
            reader.append(handle.availableData)
        }
        try process.run()
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { process.terminate() }
            server.stop()
        }

        func sendNative(_ message: BrowserBridgeMessage) throws {
            input.fileHandleForWriting.write(try NativeMessageFraming.frame(message.encoded()))
        }

        // Extension → app: hello and a blocked report.
        try sendNative(BrowserBridgeMessage(type: .hello, browser: "Zen", extensionVersion: "1.0.0"))
        let hello = log.waitFor {
            if case .hello = $0 { return true }
            return false
        }
        guard case .hello(_, let helloMessage)? = hello else { return XCTFail("The app never saw hello") }
        XCTAssertEqual(helloMessage.browser, "Zen")
        XCTAssertEqual(helloMessage.extensionVersion, "1.0.0")

        try sendNative(BrowserBridgeMessage(type: .blocked, host: "youtube.com"))
        XCTAssertNotNil(log.waitFor {
            if case .blocked(_, "youtube.com") = $0 { return true }
            return false
        })

        // App → extension: the active state.
        let active = BrowserBridgeMessage.state(active: true, domains: ["youtube.com"], sessionID: UUID())
        server.publish(active)
        XCTAssertEqual(reader.waitFor { $0.active == true }, active)

        // FocusBar goes away: the extension is told the block is off.
        server.stop()
        let failOpen = reader.waitFor { $0.active == false }
        XCTAssertEqual(failOpen?.reason, "focusbar-unavailable")

        // The browser closes the port: the bridge exits cleanly.
        try input.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertFalse(process.isRunning)
        XCTAssertEqual(process.terminationStatus, 0)
    }
}

// MARK: - Native-messaging manifests

@MainActor
final class BrowserExtensionInstallerTests: XCTestCase {
    private var root: URL!
    private var bridge: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FocusBarInstaller-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        bridge = root.appendingPathComponent("FocusBar.app/Contents/MacOS/FocusBarBrowserBridge")
        try FileManager.default.createDirectory(at: bridge.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: bridge.path, contents: Data(), attributes: [.posixPermissions: 0o755])
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeInstaller(
        installed: Set<String> = ["zen"],
        bridgeURL: URL? = nil,
        packages: ExtensionPackages = ExtensionPackages(signed: nil, unsigned: nil),
        extensionFolder: URL? = nil,
        opener: @escaping BrowserExtensionInstaller.PackageOpener = { _, _ in }
    ) -> BrowserExtensionInstaller {
        BrowserExtensionInstaller(
            applicationSupportURL: root.appendingPathComponent("Application Support", isDirectory: true),
            bridgeExecutableURL: bridgeURL ?? bridge,
            extensionFolderURL: extensionFolder,
            packages: packages,
            applicationURL: { browser in
                installed.contains(browser.id)
                    ? URL(fileURLWithPath: "/Applications/\(browser.displayName).app")
                    : nil
            },
            openPackage: opener
        )
    }

    private var signedPackage: URL { root.appendingPathComponent("FocusBarBrowserGuard-signed.xpi") }
    private var unsignedPackage: URL { root.appendingPathComponent("FocusBarBrowserGuard.xpi") }

    private func makeExtensionFolder(version: String) throws -> URL {
        let folder = root.appendingPathComponent("FocusBarFirefoxExtension", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{\"manifest_version\": 2, \"version\": \"\(version)\"}".utf8)
            .write(to: folder.appendingPathComponent("manifest.json"))
        return folder
    }

    func testInstallWritesTheSharedMozillaManifestThatZenReads() throws {
        let installer = makeInstaller(installed: ["zen"])
        XCTAssertFalse(installer.isConfigured)

        XCTAssertTrue(installer.install())

        // Zen reads the Mozilla folder, not zen/NativeMessagingHosts.
        let url = installer.manifestURL
        XCTAssertTrue(url.path.hasSuffix("Application Support/Mozilla/NativeMessagingHosts/com.kanharithsok.focusbar.json"))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("Application Support/zen").path
        ))
        let manifest = try JSONDecoder().decode(NativeHostManifest.self, from: Data(contentsOf: url))
        XCTAssertEqual(manifest, .focusBar(bridgePath: bridge.path))
        XCTAssertEqual(manifest.type, "stdio")
        XCTAssertEqual(manifest.allowedExtensions, ["focusbar@kanharithsok"])

        let json = try XCTUnwrap(String(contentsOf: url, encoding: .utf8))
        XCTAssertTrue(json.contains("\"allowed_extensions\""))

        XCTAssertEqual(installer.status, .current)
        XCTAssertTrue(installer.isConfigured)
        XCTAssertEqual(installer.lastAction, "Connected FocusBar to Zen.")
    }

    func testInstallWithoutAGeckoBrowserExplains() {
        let installer = makeInstaller(installed: [])
        XCTAssertFalse(installer.install())
        XCTAssertNotNil(installer.lastError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.manifestURL.path))
    }

    func testInstallRequiresTheBridgeExecutable() {
        let installer = makeInstaller(bridgeURL: root.appendingPathComponent("missing"))
        XCTAssertFalse(installer.install())
        XCTAssertNotNil(installer.lastError)
    }

    func testMovedAppIsRepairedButNothingNewIsCreated() throws {
        let untouched = makeInstaller(installed: ["zen"])
        untouched.repairOutdatedManifests()
        XCTAssertEqual(untouched.status, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: untouched.manifestURL.path))

        let old = makeInstaller(installed: ["zen"])
        XCTAssertTrue(old.install())

        let moved = root.appendingPathComponent("Moved/FocusBar.app/Contents/MacOS/FocusBarBrowserBridge")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: moved.path, contents: Data(), attributes: [.posixPermissions: 0o755])

        let current = makeInstaller(installed: ["zen", "firefox"], bridgeURL: moved)
        XCTAssertEqual(current.status, .outdated)

        current.repairOutdatedManifests()
        XCTAssertEqual(current.status, .current)
        let manifest = try JSONDecoder().decode(NativeHostManifest.self, from: Data(contentsOf: current.manifestURL))
        XCTAssertEqual(manifest.path, moved.path)
    }

    func testRemoveDeletesOnlyFocusBarManifests() throws {
        let installer = makeInstaller(installed: ["zen"])
        XCTAssertTrue(installer.install())

        let folder = installer.manifestURL.deletingLastPathComponent()
        let other = folder.appendingPathComponent("com.8bit.bitwarden.json")
        try Data("{\"name\":\"com.8bit.bitwarden\"}".utf8).write(to: other)

        installer.remove()

        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.manifestURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        XCTAssertFalse(installer.isConfigured)
    }

    func testSignedPackageIsPreferredAndUnsignedIsOfferedOnlyToZen() {
        let both = makeInstaller(
            installed: ["zen", "firefox"],
            packages: ExtensionPackages(signed: signedPackage, unsigned: unsignedPackage)
        )
        XCTAssertTrue(both.hasSignedPackage)
        XCTAssertEqual(both.package(for: GeckoBrowsers.zen)?.url, signedPackage)
        XCTAssertEqual(both.package(for: GeckoBrowsers.zen)?.isSigned, true)
        XCTAssertEqual(both.package(for: GeckoBrowsers.firefox)?.url, signedPackage)

        let unsignedOnly = makeInstaller(
            installed: ["zen", "firefox"],
            packages: ExtensionPackages(signed: nil, unsigned: unsignedPackage)
        )
        XCTAssertFalse(unsignedOnly.hasSignedPackage)
        XCTAssertEqual(unsignedOnly.package(for: GeckoBrowsers.zen)?.url, unsignedPackage)
        XCTAssertEqual(unsignedOnly.package(for: GeckoBrowsers.zen)?.isSigned, false)
        XCTAssertTrue(unsignedOnly.canAddExtension(to: GeckoBrowsers.zen))
        XCTAssertNil(unsignedOnly.package(for: GeckoBrowsers.firefox), "Release Firefox rejects unsigned extensions")
        XCTAssertFalse(unsignedOnly.canAddExtension(to: GeckoBrowsers.firefox))
    }

    func testAddExtensionConnectsAndOpensThePackageInThatBrowser() async throws {
        let recorder = OpenRecorder()
        let installer = makeInstaller(
            installed: ["zen", "firefox"],
            packages: ExtensionPackages(signed: nil, unsigned: unsignedPackage),
            opener: { package, application in await recorder.record(package, application) }
        )

        XCTAssertTrue(installer.addExtension(to: GeckoBrowsers.zen))
        await installer.pendingOpen?.value

        XCTAssertEqual(installer.status, .current)
        let calls = await recorder.calls
        XCTAssertEqual(calls.map(\.package), [unsignedPackage])
        XCTAssertEqual(calls.map(\.application.lastPathComponent), ["Zen.app"])
        XCTAssertNil(installer.lastError)
        XCTAssertTrue(try XCTUnwrap(installer.lastAction).contains("couldn't be verified"))
    }

    func testAddingTheSignedPackageNeedsNoSettingChange() async throws {
        let recorder = OpenRecorder()
        let installer = makeInstaller(
            installed: ["firefox"],
            packages: ExtensionPackages(signed: signedPackage, unsigned: unsignedPackage),
            opener: { package, application in await recorder.record(package, application) }
        )

        XCTAssertTrue(installer.addExtension(to: GeckoBrowsers.firefox))
        await installer.pendingOpen?.value

        let calls = await recorder.calls
        XCTAssertEqual(calls.map(\.package), [signedPackage])
        XCTAssertEqual(calls.map(\.application.lastPathComponent), ["Firefox.app"])
        let action = try XCTUnwrap(installer.lastAction)
        XCTAssertTrue(action.contains("Click Add"))
        XCTAssertFalse(action.contains("couldn't be verified"))
    }

    func testFirefoxWithoutASignedPackageChangesNothing() async {
        let recorder = OpenRecorder()
        let installer = makeInstaller(
            installed: ["firefox"],
            packages: ExtensionPackages(signed: nil, unsigned: unsignedPackage),
            opener: { package, application in await recorder.record(package, application) }
        )

        XCTAssertFalse(installer.addExtension(to: GeckoBrowsers.firefox))
        XCTAssertNil(installer.pendingOpen)
        let calls = await recorder.calls
        XCTAssertTrue(calls.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installer.manifestURL.path))
        XCTAssertNotNil(installer.lastError)
    }

    func testABrowserThatIsNotInstalledIsRefused() {
        let installer = makeInstaller(
            installed: ["firefox"],
            packages: ExtensionPackages(signed: signedPackage, unsigned: unsignedPackage)
        )
        XCTAssertFalse(installer.addExtension(to: GeckoBrowsers.zen))
        XCTAssertNotNil(installer.lastError)
        XCTAssertFalse(installer.isConfigured)
    }

    func testOpenFailureIsReported() async throws {
        struct OpenFailed: LocalizedError {
            var errorDescription: String? { "The browser didn't open." }
        }
        let installer = makeInstaller(
            packages: ExtensionPackages(signed: nil, unsigned: unsignedPackage),
            opener: { _, _ in throw OpenFailed() }
        )

        XCTAssertTrue(installer.addExtension(to: GeckoBrowsers.zen))
        await installer.pendingOpen?.value

        XCTAssertEqual(installer.lastError, "Couldn't open Zen: The browser didn't open.")
        XCTAssertNil(installer.lastAction)
    }

    func testBundledVersionDrivesTheUpdateCheck() throws {
        let installer = makeInstaller(extensionFolder: try makeExtensionFolder(version: "1.2.0"))
        XCTAssertEqual(installer.bundledExtensionVersion, "1.2.0")
        XCTAssertTrue(installer.extensionNeedsUpdate(installedVersion: "1.0.0"))
        XCTAssertTrue(installer.extensionNeedsUpdate(installedVersion: "1.1.9"))
        XCTAssertFalse(installer.extensionNeedsUpdate(installedVersion: "1.2.0"))
        XCTAssertFalse(installer.extensionNeedsUpdate(installedVersion: "1.10.0"))
        XCTAssertFalse(installer.extensionNeedsUpdate(installedVersion: nil))
        XCTAssertFalse(installer.extensionNeedsUpdate(installedVersion: ""))

        XCTAssertNil(makeInstaller().bundledExtensionVersion)
    }

    func testTemporaryInstallConnectsAndPointsAtTheManifest() throws {
        let folder = try makeExtensionFolder(version: "1.0.0")
        let installer = makeInstaller(extensionFolder: folder)

        XCTAssertTrue(installer.prepareTemporaryInstall())
        XCTAssertEqual(installer.status, .current)
        XCTAssertEqual(installer.temporaryAddOnManifestURL, folder.appendingPathComponent("manifest.json"))
        XCTAssertTrue(try XCTUnwrap(installer.lastAction).contains("about:debugging"))

        let withoutFiles = makeInstaller()
        XCTAssertFalse(withoutFiles.prepareTemporaryInstall())
        XCTAssertNotNil(withoutFiles.lastError)
    }

    func testForeignFileWithOurNameIsLeftAlone() throws {
        let installer = makeInstaller(installed: ["zen"])
        let url = installer.manifestURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let foreign = Data("{\"name\":\"someone.else\",\"description\":\"x\",\"path\":\"/x\",\"type\":\"stdio\",\"allowed_extensions\":[]}".utf8)
        try foreign.write(to: url)

        installer.refresh()
        XCTAssertEqual(installer.status, .missing)
        installer.repairOutdatedManifests()
        installer.remove()
        XCTAssertEqual(try Data(contentsOf: url), foreign)
    }
}

/// Records package opens for `BrowserExtensionInstallerTests`.
private actor OpenRecorder {
    private(set) var calls: [(package: URL, application: URL)] = []

    func record(_ package: URL, _ application: URL) {
        calls.append((package, application))
    }
}

/// Checks the packages the "Package Zen/Firefox extension" build phase put in
/// the test host app.
final class BundledExtensionPackageTests: XCTestCase {
    func testAppBundlesTheUnsignedPackageWithEveryExtensionFile() throws {
        let packages = ExtensionPackages.bundled
        let package = try XCTUnwrap(packages.unsigned, "The build phase didn't bundle FocusBarBrowserGuard.xpi")
        let folder = try XCTUnwrap(Bundle.main.url(forResource: "FocusBarFirefoxExtension", withExtension: nil))

        let expected = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix(".") }
            .sorted()
        XCTAssertTrue(expected.contains("manifest.json"))
        XCTAssertEqual(try zipEntries(of: package), expected)

        if let signed = packages.signed {
            let entries = try zipEntries(of: signed)
            XCTAssertTrue(entries.contains { $0.hasPrefix("META-INF/") }, "A bundled signed package carries Mozilla's signature")
        }
    }

    private func zipEntries(of package: URL) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", package.path]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.hasSuffix("/") }
            .sorted()
    }
}

// MARK: - Extension bridge and blocking engine

@MainActor
final class BrowserExtensionBlockingTests: XCTestCase {
    private func makeSession(endDate: Date = Date().addingTimeInterval(1_500)) -> ActiveSession {
        ActiveSession(
            kind: .hyperfocus,
            focusObject: "Write",
            plannedDuration: 1_500,
            startDate: endDate.addingTimeInterval(-1_500),
            endDate: endDate
        )
    }

    private func makeSettings(domains: [String] = ["youtube.com"]) -> (AppSettings, BlocklistPreset) {
        var settings = AppSettings.defaults()
        let preset = BlocklistPreset(name: "Test", websiteDomains: domains)
        settings.presets = [preset]
        settings.selectedPresetID = preset.id
        settings.blockApps = false
        settings.blockWebsites = true
        settings.notificationsEnabled = false
        return (settings, preset)
    }

    func testConnectionsTrackHelloAndDisconnect() {
        let bridge = BrowserExtensionBridge(socketURL: makeSocketURL())
        bridge.receive(.connected(clientID: 1))
        XCTAssertFalse(bridge.hasConnectedExtension, "A bridge counts once its extension says hello")

        bridge.receive(.hello(clientID: 1, BrowserBridgeMessage(
            type: .hello,
            browser: "  Zen  ",
            browserBundleID: "app.zen-browser.zen",
            extensionVersion: "1.0.0"
        )))
        XCTAssertEqual(bridge.connectedBrowserNames, ["Zen"])
        XCTAssertEqual(bridge.connectedBundleIDs, ["app.zen-browser.zen"])

        bridge.receive(.hello(clientID: 2, BrowserBridgeMessage(
            type: .hello,
            browser: "Firefox",
            browserBundleID: "bad bundle id; rm -rf"
        )))
        XCTAssertEqual(bridge.connectedBrowserNames, ["Zen", "Firefox"])
        XCTAssertEqual(bridge.connectedBundleIDs, ["app.zen-browser.zen"])
        XCTAssertEqual(bridge.connection(for: GeckoBrowsers.zen)?.extensionVersion, "1.0.0")
        XCTAssertEqual(
            bridge.connection(for: GeckoBrowsers.firefox)?.id, 2,
            "Without a valid bundle ID the browser's own name identifies it"
        )

        bridge.receive(.disconnected(clientID: 1))
        XCTAssertEqual(bridge.connectedBrowserNames, ["Firefox"])
        XCTAssertNil(bridge.connection(for: GeckoBrowsers.zen))
    }

    func testEngineRecordsOnlyValidMatchingExtensionReports() async throws {
        let environment = TestEnvironment()
        defer { environment.cleanup() }
        await environment.loadAll()

        let bridge = BrowserExtensionBridge(socketURL: makeSocketURL())
        let engine = BlockingEngine(
            attemptStore: environment.attempts,
            notifications: NotificationService(),
            systemBlocking: SystemBlockingClient(service: SystemBlockingService()),
            extensionBridge: bridge
        )
        var sounds: [String] = []
        engine.playSound = { sounds.append($0) }

        let (settings, preset) = makeSettings()
        let session = makeSession()
        engine.start(session: session, preset: preset, settings: settings)
        XCTAssertTrue(engine.status.extensionBlockingEnabled)

        bridge.receive(.connected(clientID: 1))
        bridge.receive(.hello(clientID: 1, BrowserBridgeMessage(type: .hello, browser: "Zen")))
        bridge.receive(.blocked(clientID: 1, host: "WWW.YouTube.com"))
        bridge.receive(.blocked(clientID: 1, host: "youtube.com"))        // duplicate within cooldown
        bridge.receive(.blocked(clientID: 1, host: "example.com"))        // not on the blocklist
        bridge.receive(.blocked(clientID: 1, host: "you tube.com"))       // not a hostname
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(environment.attempts.attempts.count, 1)
        let attempt = try XCTUnwrap(environment.attempts.attempts.first)
        XCTAssertEqual(attempt.identifier, "youtube.com")
        XCTAssertEqual(attempt.browserName, "Zen")
        XCTAssertEqual(attempt.kind, .website)
        XCTAssertEqual(attempt.sessionID, session.id)
        XCTAssertEqual(sounds, ["Tink"])

        engine.stop()
        bridge.receive(.blocked(clientID: 1, host: "m.youtube.com"))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(environment.attempts.attempts.count, 1, "Reports after the session ends are ignored")
    }

    func testEngineReportsEveryReconfiguration() {
        let bridge = BrowserExtensionBridge(socketURL: makeSocketURL())
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FocusBarEngine-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = BlockingEngine(
            attemptStore: BlockedAttemptStore(persistence: PersistenceController(directory: directory)),
            notifications: NotificationService(),
            systemBlocking: SystemBlockingClient(service: SystemBlockingService()),
            extensionBridge: bridge
        )
        var changes = 0
        engine.onConfigurationChanged = { changes += 1 }

        let (settings, preset) = makeSettings()
        engine.start(session: makeSession(), preset: preset, settings: settings)
        engine.setSuspended(true)
        engine.settingsDidChange(settings)
        engine.stop()

        XCTAssertEqual(changes, 4)
    }
}

// MARK: - Mozilla restarter

@MainActor
private final class FakeMozillaBrowsers: MozillaBrowserControlling {
    var calls: [Set<String>] = []

    func restartRunningBrowsers(skipping bundleIDs: Set<String>) async -> MozillaRestartResult {
        calls.append(bundleIDs)
        return MozillaRestartResult(restarted: ["Zen"])
    }
}

@MainActor
final class MozillaBrowserRestarterTests: XCTestCase {
    private var hostsBlocked: Bool? = false

    private func makeRestarter(_ browsers: FakeMozillaBrowsers) -> MozillaBrowserRestarter {
        MozillaBrowserRestarter(
            readHostsBlocked: { [unowned self] in self.hostsBlocked },
            browsers: browsers,
            pollInterval: 0.005,
            waitTimeout: 0.1
        )
    }

    func testRestartsOnceWhenTheBlockTurnsOnAndOff() async {
        let browsers = FakeMozillaBrowsers()
        let restarter = makeRestarter(browsers)

        hostsBlocked = true
        restarter.restartIfBlockStateChanges()
        await restarter.waitForPendingWork()
        XCTAssertEqual(browsers.calls.count, 1)
        XCTAssertEqual(restarter.lastAction, "Restarted Zen.")

        // Another reconfiguration with the block still on: no restart.
        restarter.restartIfBlockStateChanges()
        await restarter.waitForPendingWork()
        XCTAssertEqual(browsers.calls.count, 1)

        hostsBlocked = false
        restarter.restartIfBlockStateChanges()
        await restarter.waitForPendingWork()
        XCTAssertEqual(browsers.calls.count, 2)
    }

    func testNoRestartWhenASessionNeverBlocked() async {
        // A break with blocking off, a suspended break, or a preset without
        // websites ends with /etc/hosts unchanged.
        let browsers = FakeMozillaBrowsers()
        let restarter = makeRestarter(browsers)

        restarter.restartIfBlockStateChanges()   // session start, no block
        await restarter.waitForPendingWork()
        restarter.restartIfBlockStateChanges()   // session end
        await restarter.waitForPendingWork()

        XCTAssertTrue(browsers.calls.isEmpty)
    }

    func testBlockAlreadyPresentAtLaunchIsNotAChange() async {
        hostsBlocked = true
        let browsers = FakeMozillaBrowsers()
        let restarter = makeRestarter(browsers)

        restarter.restartIfBlockStateChanges()   // restored session re-applies the block
        await restarter.waitForPendingWork()
        XCTAssertTrue(browsers.calls.isEmpty)
    }

    func testSkipsBrowsersWithAConnectedExtension() async {
        let browsers = FakeMozillaBrowsers()
        let restarter = makeRestarter(browsers)
        restarter.extensionConnectedBundleIDs = { ["app.zen-browser.zen"] }

        hostsBlocked = true
        restarter.restartIfBlockStateChanges()
        await restarter.waitForPendingWork()
        XCTAssertEqual(browsers.calls, [["app.zen-browser.zen"]])
    }
}

// MARK: - Supported browsers

final class SupportedBrowsersTests: XCTestCase {
    func testBrowserListIsUniqueAndIncludesChromiumBrowsers() {
        let bundleIDs = SupportedBrowsers.all.map(\.bundleID)
        XCTAssertEqual(Set(bundleIDs).count, bundleIDs.count)
        for bundleID in [
            "com.apple.Safari",
            "com.google.Chrome",
            "com.brave.Browser",
            "com.microsoft.edgemac",
            "company.thebrowser.Browser",
            "com.vivaldi.Vivaldi",
            "net.imput.helium"
        ] {
            XCTAssertNotNil(SupportedBrowsers.browser(for: bundleID), bundleID)
        }
        XCTAssertNil(SupportedBrowsers.browser(for: "app.zen-browser.zen"))
        XCTAssertNil(SupportedBrowsers.browser(for: "org.mozilla.firefox"))
    }

    func testChromiumScriptsAddressTheAppByBundleIdentifier() {
        let brave = SupportedBrowsers.brave
        XCTAssertTrue(brave.urlScript.contains("application id \"com.brave.Browser\""))
        XCTAssertTrue(brave.urlScript.contains("URL of active tab of front window"))
        XCTAssertTrue(brave.redirectScript.contains("set URL of active tab of front window to blockedURL"))
        XCTAssertFalse(brave.redirectScript.contains("Brave\""))
    }

    @MainActor
    func testInstalledDisplayNamesFallBackToSafari() {
        XCTAssertEqual(SupportedBrowsers.installedDisplayNames(isInstalled: { _ in false }), ["Safari"])
        XCTAssertEqual(
            SupportedBrowsers.installedDisplayNames(isInstalled: { $0 == "com.brave.Browser" || $0 == "net.imput.helium" }),
            ["Brave", "Helium"]
        )
    }
}

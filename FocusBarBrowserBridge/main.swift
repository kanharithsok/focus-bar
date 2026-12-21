import Darwin
import Foundation
import os

// FocusBarBrowserBridge — the native-messaging host for the FocusBar
// Zen/Firefox extension.
//
// The browser launches this executable when the extension calls
// `runtime.connectNative`, talks to it over stdin/stdout, and closes stdin when
// the extension disconnects or the browser quits. The bridge forwards:
//
// - FocusBar's block state (from the app's user-only Unix socket) to the
//   extension, and
// - the extension's hello and blocked-hostname reports to the app.
//
// It is fail-open: whenever the app is unreachable, the extension is told the
// block is inactive. stdout carries native messages only; never print to it.

signal(SIGPIPE, SIG_IGN)

let logger = Logger(subsystem: "com.kanharithsok.FocusBar.BrowserBridge", category: "bridge")

/// Serializes writes to the browser so frames never interleave.
final class BrowserOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var lastSent: BrowserBridgeMessage?

    /// Sends `message` unless it equals the last message sent.
    func send(_ message: BrowserBridgeMessage) {
        lock.lock()
        defer { lock.unlock() }
        guard message != lastSent else { return }

        do {
            let frame = try NativeMessageFraming.frame(message.encoded())
            guard UnixSocket.writeAll(STDOUT_FILENO, frame, timeout: 5) else {
                logger.error("Browser stopped reading; exiting")
                exit(0)
            }
            lastSent = message
        } catch {
            logger.error("Couldn't send a message to the browser: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The connection to FocusBar.app, shared by the stdin and socket threads.
final class AppConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var hello: BrowserBridgeMessage?

    /// Remembers the extension's hello so it can be replayed after the app
    /// restarts, then forwards it if connected.
    func setHello(_ message: BrowserBridgeMessage) {
        lock.lock()
        hello = message
        lock.unlock()
        forward(message)
    }

    func forward(_ message: BrowserBridgeMessage) {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0, let data = try? message.encoded() else { return }
        if !UnixSocket.writeAll(fd, LineMessageBuffer.frame(data)) {
            logger.error("Couldn't write to FocusBar; dropping the connection")
            shutdown(fd, SHUT_RDWR)
        }
    }

    func attach(_ newFD: Int32) {
        lock.lock()
        fd = newFD
        let hello = self.hello
        lock.unlock()
        if let hello {
            forward(hello)
        }
    }

    func detach() {
        lock.lock()
        if fd >= 0 {
            close(fd)
            fd = -1
        }
        lock.unlock()
    }
}

let output = BrowserOutput()
let app = AppConnection()

func socketPath() -> String {
    #if DEBUG
    // Tests point the bridge at a temporary socket. Release builds always use
    // the fixed per-user location.
    if let override = ProcessInfo.processInfo.environment["FOCUSBAR_BRIDGE_SOCKET"],
       !override.isEmpty {
        return override
    }
    #endif
    return BrowserBridgeConstants.defaultSocketURL().path
}

/// Bundle identifier of the browser that launched this bridge, from the parent
/// process's executable path (for example `/Applications/Zen.app/...`).
func parentApplicationBundleID() -> String? {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    let length = proc_pidpath(getppid(), &buffer, UInt32(buffer.count))
    guard length > 0 else { return nil }
    let path = String(cString: buffer)
    guard let range = path.range(of: ".app/Contents/MacOS/", options: .backwards) else {
        return nil
    }
    let bundlePath = String(path[..<range.lowerBound]) + ".app"
    return Bundle(path: bundlePath)?.bundleIdentifier
}

/// Connects to FocusBar, relays its state lines to the browser, and reports an
/// inactive block whenever the app is unreachable.
func runAppConnectionLoop(path: String) {
    while true {
        let fd: Int32
        do {
            fd = try UnixSocket.connect(path: path)
        } catch {
            output.send(.state(active: false, reason: "focusbar-unavailable"))
            Thread.sleep(forTimeInterval: 2)
            continue
        }

        guard UnixSocket.peerIsCurrentUser(fd) else {
            logger.error("Refusing a FocusBar socket owned by another user")
            close(fd)
            output.send(.state(active: false, reason: "focusbar-unavailable"))
            Thread.sleep(forTimeInterval: 2)
            continue
        }

        app.attach(fd)
        var buffer = LineMessageBuffer()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)

        readLoop: while true {
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }

            let lines: [Data]
            do {
                lines = try buffer.append(Data(chunk[0..<count]))
            } catch {
                logger.error("FocusBar sent an oversized message; reconnecting")
                break readLoop
            }

            for line in lines {
                guard let message = try? BrowserBridgeMessage.decode(line),
                      message.type == .state
                else {
                    continue
                }
                output.send(message)
            }
        }

        app.detach()
        output.send(.state(active: false, reason: "focusbar-unavailable"))
        Thread.sleep(forTimeInterval: 1)
    }
}

/// Reads exactly `count` bytes from stdin; nil at end of input.
func readStdin(count: Int) -> Data? {
    var data = Data(count: count)
    var offset = 0
    while offset < count {
        let result = data.withUnsafeMutableBytes { raw in
            read(STDIN_FILENO, raw.baseAddress!.advanced(by: offset), count - offset)
        }
        if result < 0, errno == EINTR { continue }
        guard result > 0 else { return nil }
        offset += result
    }
    return data
}

let parentBundleID = parentApplicationBundleID()
let path = socketPath()

let connectionThread = Thread {
    runAppConnectionLoop(path: path)
}
connectionThread.name = "FocusBar connection"
connectionThread.start()

// Main thread: read native messages until the browser closes stdin.
while true {
    guard let header = readStdin(count: 4) else { break }

    let length: Int
    do {
        length = try NativeMessageFraming.payloadLength(header: header)
    } catch {
        logger.error("Browser sent an oversized message; exiting")
        break
    }
    guard let payload = length == 0 ? Data() : readStdin(count: length) else { break }
    guard var message = try? BrowserBridgeMessage.decode(payload) else { continue }

    switch message.type {
    case .hello:
        message.browserBundleID = parentBundleID
        message.browser = message.browser.map { String($0.prefix(64)) }
        message.browserVersion = message.browserVersion.map { String($0.prefix(64)) }
        message.extensionVersion = message.extensionVersion.map { String($0.prefix(32)) }
        app.setHello(message)
    case .blocked:
        guard let host = message.host, !host.isEmpty, host.utf8.count <= 253 else { continue }
        app.forward(BrowserBridgeMessage(type: .blocked, host: host))
    case .state:
        // Only the app publishes state.
        continue
    }
}

exit(0)

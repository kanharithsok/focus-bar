import Darwin
import Foundation
import os

/// The app end of the browser bridge: a Unix-domain socket in FocusBar's
/// Application Support folder that `FocusBarBrowserBridge` processes connect
/// to. It pushes the current block state to every bridge and reports what the
/// extensions send back.
///
/// All state is confined to `queue`. The socket file is mode 0600 and every
/// peer must run as the current user, so it adds no access beyond what the
/// user's own processes already have to FocusBar's data.
final class BrowserBridgeServer: @unchecked Sendable {
    enum Event: Equatable, Sendable {
        case connected(clientID: Int)
        case hello(clientID: Int, BrowserBridgeMessage)
        case blocked(clientID: Int, host: String)
        case disconnected(clientID: Int)
    }

    enum ServerError: LocalizedError, Equatable {
        case alreadyServed
        case notASocket
        case socket(String)

        var errorDescription: String? {
            switch self {
            case .alreadyServed:
                return "Another copy of FocusBar is already connected to the browser extension. Quit it, then try again."
            case .notASocket:
                return "FocusBar couldn't create its browser bridge because an unexpected file is in the way."
            case .socket(let message):
                return "FocusBar couldn't start its browser bridge: \(message)"
            }
        }
    }

    private final class Client {
        let id: Int
        let fd: Int32
        let source: DispatchSourceRead
        var buffer = LineMessageBuffer()

        init(id: Int, fd: Int32, source: DispatchSourceRead) {
            self.id = id
            self.fd = fd
            self.source = source
        }
    }

    private let socketURL: URL
    private let queue = DispatchQueue(label: "com.kanharithsok.FocusBar.browser-bridge")
    private let onEvent: @Sendable (Event) -> Void
    private let logger = Logger(subsystem: "com.kanharithsok.FocusBar", category: "browser-bridge")

    private var listenSource: DispatchSourceRead?
    private var clients: [Int: Client] = [:]
    private var nextClientID = 1
    private var currentStateLine: Data
    private var isRunning = false

    init(socketURL: URL, onEvent: @escaping @Sendable (Event) -> Void) {
        self.socketURL = socketURL
        self.onEvent = onEvent
        self.currentStateLine = LineMessageBuffer.frame(
            (try? BrowserBridgeMessage.inactive.encoded()) ?? Data()
        )
    }

    deinit {
        listenSource?.cancel()
        for client in clients.values {
            client.source.cancel()
        }
        if isRunning {
            unlink(socketURL.path)
        }
    }

    func start() throws {
        try queue.sync {
            guard !isRunning else { return }
            try bindAndListen()
            isRunning = true
        }
    }

    func stop() {
        queue.sync {
            guard isRunning else { return }
            isRunning = false
            listenSource?.cancel()
            listenSource = nil
            for client in clients.values {
                client.source.cancel()
                onEvent(.disconnected(clientID: client.id))
            }
            clients.removeAll()
            unlink(socketURL.path)
        }
    }

    /// Stores `state` and sends it to every connected bridge. New bridges
    /// receive the latest state as soon as they connect.
    func publish(_ state: BrowserBridgeMessage) {
        guard let data = try? state.encoded() else { return }
        let line = LineMessageBuffer.frame(data)
        queue.async { [self] in
            currentStateLine = line
            for client in Array(clients.values) where !UnixSocket.writeAll(client.fd, line) {
                disconnect(client)
            }
        }
    }

    // MARK: - Private (queue)

    private func bindAndListen() throws {
        let path = socketURL.path
        var address: sockaddr_un
        do {
            address = try UnixSocket.makeAddress(path: path)
        } catch {
            throw ServerError.socket(error.localizedDescription)
        }

        try FileManager.default.createDirectory(
            at: socketURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try removeStaleSocket(at: path)

        let fd: Int32
        do {
            fd = try UnixSocket.makeSocket()
        } catch {
            throw ServerError.socket(error.localizedDescription)
        }

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            throw ServerError.socket(message)
        }
        chmod(path, 0o600)

        guard listen(fd, 8) == 0 else {
            let message = String(cString: strerror(errno))
            close(fd)
            unlink(path)
            throw ServerError.socket(message)
        }
        UnixSocket.setNonBlocking(fd)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptClients(listenFD: fd)
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        listenSource = source
    }

    /// Removes a socket file left by a FocusBar that quit without cleaning up.
    /// Refuses to replace a socket another running copy is still serving, and
    /// never deletes anything that isn't a socket.
    private func removeStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else {
            throw ServerError.notASocket
        }
        if let fd = try? UnixSocket.connect(path: path) {
            close(fd)
            throw ServerError.alreadyServed
        }
        unlink(path)
    }

    private func acceptClients(listenFD: Int32) {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }

            guard UnixSocket.peerIsCurrentUser(fd) else {
                logger.error("Rejected a browser bridge connection from another user")
                close(fd)
                continue
            }

            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            UnixSocket.setNonBlocking(fd)

            let id = nextClientID
            nextClientID += 1
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let client = Client(id: id, fd: fd, source: source)
            source.setEventHandler { [weak self, weak client] in
                guard let self, let client else { return }
                self.read(from: client)
            }
            source.setCancelHandler {
                close(fd)
            }
            clients[id] = client
            source.resume()

            onEvent(.connected(clientID: id))
            if !UnixSocket.writeAll(fd, currentStateLine) {
                disconnect(client)
            }
        }
    }

    private func read(from client: Client) {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        let count = Darwin.read(client.fd, &chunk, chunk.count)

        if count < 0, errno == EAGAIN || errno == EINTR {
            return
        }
        guard count > 0 else {
            disconnect(client)
            return
        }

        let lines: [Data]
        do {
            lines = try client.buffer.append(Data(chunk[0..<count]))
        } catch {
            logger.error("Browser bridge sent an oversized message; disconnecting")
            disconnect(client)
            return
        }

        for line in lines {
            guard let message = try? BrowserBridgeMessage.decode(line) else { continue }
            switch message.type {
            case .hello:
                onEvent(.hello(clientID: client.id, message))
            case .blocked:
                if let host = message.host, !host.isEmpty, host.utf8.count <= 253 {
                    onEvent(.blocked(clientID: client.id, host: host))
                }
            case .state:
                continue
            }
        }
    }

    private func disconnect(_ client: Client) {
        guard clients.removeValue(forKey: client.id) != nil else { return }
        client.source.cancel()
        onEvent(.disconnected(clientID: client.id))
    }
}

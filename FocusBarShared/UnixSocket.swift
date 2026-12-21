import Darwin
import Foundation

/// Minimal POSIX helpers for the local browser-bridge socket. Used by the app
/// (listener) and `FocusBarBrowserBridge` (client). Not compiled into the
/// privileged helper.
enum UnixSocket {
    enum SocketError: LocalizedError, Equatable {
        case pathTooLong
        case system(String, Int32)

        var errorDescription: String? {
            switch self {
            case .pathTooLong:
                return "The browser bridge socket path is too long."
            case .system(let call, let code):
                return "\(call) failed: \(String(cString: strerror(code)))"
            }
        }
    }

    static func makeAddress(path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else {
            throw SocketError.pathTooLong
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    /// Creates a stream socket that never raises SIGPIPE.
    static func makeSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.system("socket", errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    /// Connects to `path`, returning the descriptor or throwing.
    static func connect(path: String) throws -> Int32 {
        var address = try makeAddress(path: path)
        let fd = try makeSocket()
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            close(fd)
            throw SocketError.system("connect", code)
        }
        return fd
    }

    /// True when the peer process runs as the same user as this process.
    static func peerIsCurrentUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return false }
        return uid == getuid()
    }

    static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    /// Writes every byte, waiting up to `timeout` for a slow reader on a
    /// non-blocking descriptor. Returns false if the peer is gone or stuck.
    static func writeAll(_ fd: Int32, _ data: Data, timeout: TimeInterval = 1) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        return data.withUnsafeBytes { raw -> Bool in
            guard var pointer = raw.baseAddress else { return true }
            var remaining = raw.count

            while remaining > 0 {
                let written = write(fd, pointer, remaining)
                if written > 0 {
                    pointer = pointer.advanced(by: written)
                    remaining -= written
                    continue
                }
                if written < 0, errno == EINTR { continue }
                guard written < 0, errno == EAGAIN || errno == EWOULDBLOCK else {
                    return false
                }

                let milliseconds = Int32(max(0, deadline.timeIntervalSinceNow) * 1_000)
                guard milliseconds > 0 else { return false }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&descriptor, 1, milliseconds) > 0 else { return false }
            }
            return true
        }
    }
}

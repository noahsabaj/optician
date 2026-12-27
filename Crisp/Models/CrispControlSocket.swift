import Darwin
import Foundation

/// The local socket crispctl reaches the app through, and all that both ends do the same way.
enum CrispControlSocket {
    static let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("opticianctl.sock").path

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// For right after the call that failed: the next one overwrites `errno`.
    static func failed(_ operation: String, _ code: Int32 = errno) -> Failure {
        Failure("control socket \(operation) failed: \(String(cString: strerror(code)))")
    }

    static func checkPath() throws(Failure) {
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw Failure("control socket path is too long")
        }
    }

    /// A socket, and made by this user.
    static func isOurs(_ info: stat) -> Bool {
        info.st_uid == geteuid() && info.st_mode & S_IFMT == S_IFSOCK
    }

    /// Calls `bind` or `connect` with the socket's address.
    static func withAddress(_ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            path.withCString { bytes.baseAddress?.copyMemory(from: $0, byteCount: path.utf8.count + 1) }
        }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                call($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// Timeouts in seconds, and an error instead of a signal when the other end is gone.
    static func configure(_ socket: Int32, receiveTimeout: Int, sendTimeout: Int = 2) -> Bool {
        func set<Value>(_ option: Int32, _ value: Value) -> Bool {
            withUnsafePointer(to: value) {
                setsockopt(socket, SOL_SOCKET, option, $0, socklen_t(MemoryLayout<Value>.size)) == 0
            }
        }
        return set(SO_RCVTIMEO, timeval(tv_sec: receiveTimeout, tv_usec: 0))
            && set(SO_SNDTIMEO, timeval(tv_sec: sendTimeout, tv_usec: 0))
            && set(SO_NOSIGPIPE, Int32(1))
    }

    static func peerIsCurrentUser(_ socket: Int32) -> Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(socket, &user, &group) == 0 && user == geteuid()
    }

    static func write(_ data: Data, to socket: Int32) throws(Failure) {
        var rest = data[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.send(socket, $0.baseAddress, $0.count, 0) }
            if count > 0 {
                rest = rest.dropFirst(count)
            } else if count == 0 || errno != EINTR {
                throw failed("write")
            }
        }
    }

    /// One newline-ended message. `giveUp` runs after each read that didn't complete it, with that read's error
    /// if it failed, and says why to stop.
    static func read(
        from socket: Int32, maximumBytes: Int, giveUp: (_ error: Int32?) -> String?
    ) throws(Failure) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = Darwin.recv(socket, &buffer, buffer.count, 0)
            let error = count < 0 && errno != EINTR ? errno : nil
            if count > 0 { data.append(contentsOf: buffer.prefix(count)) }
            switch CrispControlFrame.parse(data, maximumBytes: maximumBytes, endOfStream: count == 0) {
            case .frame(let frame): return frame
            case .failure(let message): throw Failure(message)
            case .incomplete: if let reason = giveUp(error) { throw Failure(reason) }
            }
        }
    }
}

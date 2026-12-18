import Darwin
import Foundation

/// 1Password's host on Chromium tabs, started by the browser itself.
///
/// 1Password-BrowserSupport knows its browser as the running application
/// that started it: it looks its parent up as a LaunchServices app
/// ("Verifying browser <path>") and logs "Failed to get browser's path"
/// when the parent is a plain process (evals/extensions/
/// onepassword_parent_kind.sh: the same signed parent is found once it is
/// checked in as an app, not before). Chrome, and Yab on WebKit tabs, start
/// it from the browser app. On Chromium tabs it was the child of Yab's door
/// (`yab --yab-native-messaging`, ChromiumNativeHostLauncher), a bare
/// process, so every connection went on unverified: no path, a popup left
/// loading or locked, and with the extension in two spaces each new host
/// cut the other off (feedback 3146, register 3019).
///
/// So the door hands its pipes to the browser over a private socket, the
/// browser checks the door is its own (ChromiumNativeHostLauncher.isDoor)
/// and starts the host on them as its child, and the door goes on passing
/// bytes and ending the host as before. The door keeps its connection open
/// while it serves: when it closes, for any reason, a host still running
/// after `ChromiumNativeHostLauncher.hostGrace` is ended here.
enum ChromiumHostStarter {
    /// The browser's socket, in the user's private temporary folder.
    static func socketPath(owner: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return nil }
        let folder = String(cString: buffer)
        let path = (folder.hasSuffix("/") ? folder : folder + "/") + "yab-hosts-\(owner).sock"
        return path.utf8.count < 104 ? path : nil
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var server: Server?

    /// In the browser, before CEF can start a door. Once per run.
    static func startForBrowser() {
        lock.lock(); defer { lock.unlock() }
        guard server == nil, let path = socketPath(owner: getpid()) else { return }
        server = try? Server(path: path, admit: { ChromiumNativeHostLauncher.isDoor($0) },
                             program: { try onePasswordProgram(manifest: $0, origin: $1) })
    }

    /// At quit, as ExtensionNative.endAll: hosts end with the browser.
    static func endAll() {
        lock.lock(); let current = server; lock.unlock()
        current?.endAll()
    }

    /// Only 1Password's host, from a manifest the door was given and checked.
    static func onePasswordProgram(manifest: URL, origin: String) throws -> URL {
        let data = try Data(contentsOf: manifest)
        guard (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["name"] as? String == ChromiumNativeHostLauncher.onePassword else {
            throw CocoaError(.fileReadNoPermission)
        }
        return try ChromiumNativeHostLauncher.program(manifestAt: manifest, origin: origin)
    }

    // MARK: The browser's side

    final class Server: @unchecked Sendable {
        let path: String
        private let socket: Int32
        private let admit: @Sendable (Int32) -> Bool
        private let program: @Sendable (URL, String) throws -> URL
        private let lock = NSLock()
        private var live: Set<Int32> = []

        init(path: String, admit: @escaping @Sendable (Int32) -> Bool,
             program: @escaping @Sendable (URL, String) throws -> URL) throws {
            self.path = path
            self.admit = admit
            self.program = program
            unlink(path)
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            guard ChromiumHostStarter.withAddress(path, { bind(fd, $0, $1) }) == 0,
                  chmod(path, 0o600) == 0, Darwin.listen(fd, 16) == 0 else {
                let failure = errno
                close(fd)
                throw POSIXError(.init(rawValue: failure) ?? .EIO)
            }
            socket = fd
            let thread = Thread { [self] in acceptLoop() }
            thread.name = "Native host starter"
            thread.start()
        }

        private func acceptLoop() {
            while true {
                let connection = accept(socket, nil, nil)
                if connection < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    return
                }
                _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
                Thread.detachNewThread { [self] in serve(connection) }
            }
        }

        private func serve(_ connection: Int32) {
            defer { close(connection) }
            var peer: pid_t = 0
            var size = socklen_t(MemoryLayout<pid_t>.size)
            guard getsockopt(connection, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0, peer > 1, admit(peer) else { return }
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            _ = setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            guard let (body, ends) = ChromiumHostStarter.receive(connection) else { return }
            var pid: Int32 = -1
            if ends.count == 3,
               let request = try? JSONSerialization.jsonObject(with: body) as? [String: String],
               let manifest = request["manifest"], manifest.hasPrefix("/"), let origin = request["origin"],
               let host = try? program(URL(fileURLWithPath: manifest), origin) {
                pid = ChromiumHostStarter.spawn(host, arguments: [origin], ends: ends) ?? -1
            }
            ends.forEach { close($0) }
            let reply = withUnsafeBytes(of: pid) { Data($0) }
            _ = reply.withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            guard pid > 0 else { return }
            lock.withLock { _ = live.insert(pid) }
            let reaped = DispatchSemaphore(value: 0)
            Thread.detachNewThread { [self] in
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0, errno == EINTR {}
                lock.withLock { _ = live.remove(pid) }
                reaped.signal()
            }
            // The door holds this open while it serves; its end is the host's.
            timeout = timeval(tv_sec: 0, tv_usec: 0)
            _ = setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var byte: UInt8 = 0
            while true {
                let count = read(connection, &byte, 1)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { break }
            }
            if reaped.wait(timeout: .now() + ChromiumNativeHostLauncher.hostGrace) == .timedOut {
                // Not reaped yet, so the pid is still this host's.
                kill(pid, SIGKILL)
            }
        }

        func endAll() {
            let hosts = lock.withLock { live }
            hosts.forEach { kill($0, SIGKILL) }
            unlink(path)
        }

        var running: Set<Int32> { lock.withLock { live } }
    }

    /// The host as this process's child, on `ends` as its stdin, stdout and
    /// stderr and nothing else of this process's.
    static func spawn(_ program: URL, arguments: [String], ends: [Int32]) -> Int32? {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        for (target, end) in ends.enumerated() { posix_spawn_file_actions_adddup2(&actions, end, Int32(target)) }
        var everything = sigset_t(), nothing = sigset_t()
        sigfillset(&everything)
        sigemptyset(&nothing)
        posix_spawnattr_setsigdefault(&attributes, &everything)
        posix_spawnattr_setsigmask(&attributes, &nothing)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        let argv = ([program.path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, program.path, &actions, &attributes, argv, environ) == 0, pid > 0 else { return nil }
        return pid
    }

    // MARK: The door's side

    /// Asks the browser `owner` to start 1Password's host on `ends`. The
    /// connection stays open for as long as the door runs. Nil when the
    /// browser can't be reached or says no: the door starts it as before.
    static func ask(owner: Int32, manifest: URL, origin: String, ends handles: [FileHandle]) -> Int32? {
        guard let path = socketPath(owner: owner) else { return nil }
        let connection = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard connection >= 0 else { return nil }
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        var keep = false
        defer { if !keep { close(connection) } }
        var peer: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard withAddress(path, { connect(connection, $0, $1) }) == 0,
              getsockopt(connection, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0, peer == owner else { return nil }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var opened: [Int32] = []
        defer { opened.forEach { close($0) } }
        let ends: [Int32] = handles.map { handle in
            let fd = handle.fileDescriptor
            if fd >= 0 { return fd }
            let null = open("/dev/null", O_RDWR | O_CLOEXEC)
            opened.append(null)
            return null
        }
        guard !ends.contains(where: { $0 < 0 }),
              let body = try? JSONSerialization.data(withJSONObject: ["manifest": manifest.path, "origin": origin]),
              send(connection, body: body, ends: ends) else { return nil }
        var pid: Int32 = 0
        var got = 0
        while got < 4 {
            let count = withUnsafeMutableBytes(of: &pid) { read(connection, $0.baseAddress! + got, 4 - got) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            got += count
        }
        guard pid > 1 else { return nil }
        keep = true
        return pid
    }

    // MARK: Descriptors over the socket

    private static let header = MemoryLayout<cmsghdr>.size
    private static func aligned(_ n: Int) -> Int { (n + 3) & ~3 }

    static func send(_ socket: Int32, body: Data, ends: [Int32]) -> Bool {
        let payload = ends.count * MemoryLayout<Int32>.size
        var control = [UInt8](repeating: 0, count: aligned(header) + aligned(payload))
        control.withUnsafeMutableBytes { raw in
            let message = raw.baseAddress!.assumingMemoryBound(to: cmsghdr.self)
            message.pointee.cmsg_len = socklen_t(aligned(header) + payload)
            message.pointee.cmsg_level = SOL_SOCKET
            message.pointee.cmsg_type = SCM_RIGHTS
            for (index, end) in ends.enumerated() {
                raw.storeBytes(of: end, toByteOffset: aligned(header) + index * 4, as: Int32.self)
            }
        }
        var bytes = [UInt8](body)
        return bytes.withUnsafeMutableBytes { data in
            control.withUnsafeMutableBytes { controlBytes in
                var vector = iovec(iov_base: data.baseAddress, iov_len: data.count)
                return withUnsafeMutablePointer(to: &vector) { vectorPointer in
                    var message = msghdr(msg_name: nil, msg_namelen: 0, msg_iov: vectorPointer, msg_iovlen: 1,
                                         msg_control: controlBytes.baseAddress, msg_controllen: socklen_t(controlBytes.count), msg_flags: 0)
                    var sent = -1
                    repeat { sent = sendmsg(socket, &message, 0) } while sent < 0 && errno == EINTR
                    return sent == data.count
                }
            }
        }
    }

    /// One message and the descriptors that came with it (each close-on-exec).
    static func receive(_ socket: Int32) -> (Data, [Int32])? {
        var bytes = [UInt8](repeating: 0, count: 8192)
        var control = [UInt8](repeating: 0, count: aligned(header) + 16 * 4)
        var ends: [Int32] = []
        let count: Int = bytes.withUnsafeMutableBytes { data in
            control.withUnsafeMutableBytes { controlBytes in
                var vector = iovec(iov_base: data.baseAddress, iov_len: data.count)
                return withUnsafeMutablePointer(to: &vector) { vectorPointer in
                    var message = msghdr(msg_name: nil, msg_namelen: 0, msg_iov: vectorPointer, msg_iovlen: 1,
                                         msg_control: controlBytes.baseAddress, msg_controllen: socklen_t(controlBytes.count), msg_flags: 0)
                    var got = -1
                    repeat { got = recvmsg(socket, &message, 0) } while got < 0 && errno == EINTR
                    var offset = 0
                    let length = Int(message.msg_controllen)
                    while got >= 0, offset + header <= length {
                        let entry = controlBytes.baseAddress!.advanced(by: offset).assumingMemoryBound(to: cmsghdr.self).pointee
                        let entryLength = Int(entry.cmsg_len)
                        guard entryLength >= header, offset + entryLength <= length else { break }
                        if entry.cmsg_level == SOL_SOCKET, entry.cmsg_type == SCM_RIGHTS {
                            let first = offset + aligned(header)
                            for at in stride(from: first, to: offset + entryLength, by: 4) {
                                let fd = controlBytes.load(fromByteOffset: at, as: Int32.self)
                                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                                ends.append(fd)
                            }
                        }
                        offset += aligned(entryLength)
                    }
                    if got >= 0, message.msg_flags & MSG_CTRUNC != 0 { got = -1 }
                    return got
                }
            }
        }
        guard count > 0 else { ends.forEach { close($0) }; return nil }
        return (Data(bytes.prefix(count)), ends)
    }

    static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { errno = ENAMETOOLONG; return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}

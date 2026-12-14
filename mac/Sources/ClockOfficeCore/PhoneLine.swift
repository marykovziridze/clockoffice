import Foundation

/// The line from this Mac's Tailscale address to the phone's door. The door itself (`PhoneDoor`) speaks TLS on
/// 127.0.0.1; this listens on the one Tailscale address, asks whose device is calling before a byte is read, and
/// passes the bytes on as they are: still encrypted, it cannot read them.
///
/// Plain sockets, because Network.framework's own listener never finished a connection from this Mac to its own
/// Tailscale address (macOS 27.2, 2026-12-14: "preparing" until it timed out), which is how a simulator calls.
final class PhoneLine: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let life: TimeInterval, idle: TimeInterval
    private let lock = NSLock()
    private var closed = false
    private var calls: Set<Int32> = []

    static let callLimit = 24

    /// `admit`: whether a caller's address is welcome. `expect`: told the local port each passed-on call comes from,
    /// before it arrives at the door, which takes no others.
    /// `life`, `idle`: how long a call may last, and how long without a byte.
    init(address: String, port: UInt16, door: UInt16, life: TimeInterval = 120, idle: TimeInterval = 30, admit: @escaping @Sendable (String) -> Bool, expect: @escaping @Sendable (UInt16, String) -> Void) throws {
        func fail() -> Tailnet.Problem { .init("The phone page could not open its address on this Mac (error \(errno)). Is Tailscale on?") }
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw fail() }
        Self.prepare(s)
        guard var at = Self.address(address, port), Self.with(&at, { bind(s, $0, $1) }) == 0, listen(s, 32) == 0, let real = Self.port(of: s) else {
            let e = fail(); Darwin.close(s); throw e
        }
        fd = s; self.life = life; self.idle = idle
        self.port = real
        let t = Thread { [weak self] in
            while true {
                var who = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
                let call = withUnsafeMutablePointer(to: &who) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(s, $0, &n) } }
                guard let self, !self.lock.withLock({ self.closed }) else { if call >= 0 { Darwin.close(call) }; return }
                // Out of file handles, or a caller that hung up at once: not a reason to stop listening, nor to spin.
                guard call >= 0 else { usleep(50_000); continue }
                guard self.lock.withLock({ () -> Bool in guard self.calls.count < Self.callLimit else { return false }; self.calls.insert(call); return true }) else { Darwin.close(call); continue }
                Self.prepare(call)
                var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var ip = who.sin_addr
                let name = inet_ntop(AF_INET, &ip, &text, socklen_t(text.count)) == nil ? "" : String(cString: text)
                Thread.detachNewThread { self.carry(call, from: name, door: door, admit: admit, expect: expect) }
            }
        }
        t.name = "clockoffice.phone-line"
        t.start()
    }

    /// Closes the address and every call on it.
    func close() {
        let open: Set<Int32>? = lock.withLock { guard !closed else { return nil }; closed = true; return calls }
        guard let open else { return }
        open.forEach { _ = shutdown($0, SHUT_RDWR) }
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
    }
    deinit { close() }

    private func carry(_ call: Int32, from: String, door: UInt16, admit: (String) -> Bool, expect: (UInt16, String) -> Void) {
        defer { lock.withLock { _ = calls.remove(call) }; Darwin.close(call) }
        guard admit(from), !lock.withLock({ closed }) else { return }
        let inner = socket(AF_INET, SOCK_STREAM, 0)
        guard inner >= 0 else { return }
        defer { Darwin.close(inner) }
        Self.prepare(inner)
        guard var any = Self.address("127.0.0.1", 0), Self.with(&any, { bind(inner, $0, $1) }) == 0, let mine = Self.port(of: inner) else { return }
        expect(mine, from)
        guard var to = Self.address("127.0.0.1", door), Self.with(&to, { connect(inner, $0, $1) }) == 0 else { return }
        // Both ways until one side ends; a while without a byte ends it too.
        let ends = Date().addingTimeInterval(life)
        var buf = [UInt8](repeating: 0, count: 65_536)
        var watch = [pollfd(fd: call, events: Int16(POLLIN), revents: 0), pollfd(fd: inner, events: Int16(POLLIN), revents: 0)]
        var left = 2
        while left > 0, Date() < ends {
            guard poll(&watch, 2, Int32(idle * 1000)) > 0 else { return }
            for i in 0..<2 where watch[i].fd >= 0 && watch[i].revents != 0 {
                let n = recv(watch[i].fd, &buf, buf.count, 0)
                let other = i == 0 ? inner : call
                if n <= 0 {
                    if n < 0 { return }
                    shutdown(other, SHUT_WR); watch[i].fd = -1; left -= 1
                    continue
                }
                var sent = 0
                while sent < n {
                    let w = buf.withUnsafeBytes { send(other, $0.baseAddress! + sent, n - sent, 0) }
                    guard w > 0 else { return }
                    sent += w
                }
            }
        }
    }

    // MARK: Sockets

    private static func prepare(_ fd: Int32) {
        var on: Int32 = 1, wait = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    private static func address(_ ip: String, _ port: UInt16) -> sockaddr_in? {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian
        return inet_pton(AF_INET, ip, &a.sin_addr) == 1 ? a : nil
    }
    private static func with(_ a: inout sockaddr_in, _ run: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { run($0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }
    private static func port(of fd: Int32) -> UInt16? {
        var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &n) } } == 0
        return ok ? UInt16(bigEndian: a.sin_port) : nil
    }
}

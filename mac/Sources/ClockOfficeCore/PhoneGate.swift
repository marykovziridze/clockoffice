import Foundation
import CommonCrypto

/// The phone page's lock: a passcode set on this Mac, one unlock at a time, a fixed five minutes.
///
/// - The passcode is kept only as a salted, slow hash (PBKDF2), in a file only this user can read.
/// - Every try is counted on disk before it is checked, so neither a restart nor tries sent side by side give extra
///   ones. After five wrong ones nothing unlocks until the user says so on this Mac.
/// - An unlock ends five minutes after it began. Looking around does not stretch it, and the phone has no say in it.
public final class PhoneGate: @unchecked Sendable {
    public static let unlockSeconds: TimeInterval = 300
    public static let maxWrong = 5
    public static let digits = 6...12

    public enum Answer: Equatable, Sendable {
        case open(token: String), wrong(left: Int), blocked, notSet
        /// The try could not be counted on disk, so it was not checked.
        case failed
    }

    struct Record: Codable { var salt: Data; var hash: Data; var rounds: Int; var wrong: Int; var digits: Int? }

    private let file: URL
    private let rounds: Int
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var session: (token: String, until: TimeInterval)?

    /// `now` counts on while the Mac sleeps and does not follow changes of the wall clock.
    public init(file: URL, rounds: Int = 600_000,
                now: @escaping @Sendable () -> TimeInterval = { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }) {
        self.file = file; self.rounds = rounds; self.now = now
    }

    // MARK: On the Mac

    /// Why a passcode is refused, in words for the person choosing it; nil when it is fine.
    public static func problem(_ code: String) -> String? {
        guard code.utf8.allSatisfy({ (48...57).contains($0) }) else { return "Use digits only." }
        guard digits.contains(code.utf8.count) else { return "Use \(digits.lowerBound) to \(digits.upperBound) digits." }
        let d = code.utf8.map(Int.init), steps = Set(zip(d, d.dropFirst()).map { $1 - $0 })
        if steps.count == 1, let s = steps.first, abs(s) <= 1 { return "That one is too easy to guess." }
        return nil
    }

    public var isSet: Bool { lock.withLock { read() != nil } }
    /// How many digits it has; nil for one set before this was kept, until it is next used.
    public var length: Int? { lock.withLock { read()?.digits } }
    /// Too many wrong tries: only `letTryAgain` opens it again.
    public var isBlocked: Bool { lock.withLock { (read()?.wrong ?? 0) >= Self.maxWrong } }

    /// Sets a new passcode. The phone is locked and the count of wrong tries starts over.
    public func set(_ code: String) -> Bool {
        guard Self.problem(code) == nil else { return false }
        var salt = Data(count: 16)
        guard salt.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess,
              let hash = Self.derive(code, salt: salt, rounds: rounds) else { return false }
        return lock.withLock {
            session = nil
            return write(Record(salt: salt, hash: hash, rounds: rounds, wrong: 0, digits: code.utf8.count))
        }
    }

    @discardableResult
    public func letTryAgain() -> Bool {
        lock.withLock { guard var r = read() else { return false }; r.wrong = 0; return write(r) }
    }

    /// Whether a phone is unlocked right now.
    public var isOpen: Bool { lock.withLock { session.map { $0.until > now() } ?? false } }
    public func lockNow() { lock.withLock { session = nil } }

    // MARK: From the phone

    public func unlock(_ code: String) -> Answer {
        lock.withLock {
            guard var r = read() else { return .notSet }
            guard r.wrong < Self.maxWrong else { return .blocked }
            r.wrong += 1
            guard write(r) else { return .failed }
            guard code.utf8.count <= Self.digits.upperBound, let hash = Self.derive(code, salt: r.salt, rounds: r.rounds),
                  Self.same(hash, r.hash) else {
                // A wrong passcode also ends an unlock that was running.
                session = nil
                return r.wrong >= Self.maxWrong ? .blocked : .wrong(left: Self.maxWrong - r.wrong)
            }
            r.wrong = 0; r.digits = code.utf8.count
            guard write(r), let token = Self.token() else { return .failed }
            session = (token, now() + Self.unlockSeconds)
            return .open(token: token)
        }
    }

    /// Seconds this token is still good for; nil when it opens nothing.
    public func left(_ token: String?) -> TimeInterval? {
        lock.withLock {
            guard let s = session else { return nil }
            let left = s.until - now()
            guard left > 0 else { session = nil; return nil }
            guard let token, Self.same(Data(token.utf8), Data(s.token.utf8)) else { return nil }
            return left
        }
    }

    // MARK: Pieces

    private func read() -> Record? {
        guard let d = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: d)
    }

    /// Written whole or not at all, and readable by this user only from the first moment.
    private func write(_ r: Record) -> Bool {
        guard let d = try? JSONEncoder().encode(r) else { return false }
        let next = file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".new")
        unlink(next.path)
        let fd = open(next.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        let wrote = d.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, d.count) } == d.count && fsync(fd) == 0
        Darwin.close(fd)
        return wrote && rename(next.path, file.path) == 0
    }

    static func derive(_ code: String, salt: Data, rounds: Int) -> Data? {
        var out = Data(count: 32)
        let pw = Array(code.utf8).map { CChar(bitPattern: $0) }
        let status = out.withUnsafeMutableBytes { o in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw, pw.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                                     o.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        return status == kCCSuccess ? out : nil
    }

    private static func token() -> String? {
        var d = Data(count: 32)
        guard d.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else { return nil }
        return d.map { String(format: "%02x", $0) }.joined()
    }

    /// Compares without stopping at the first difference.
    static func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

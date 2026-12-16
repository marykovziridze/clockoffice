import CryptoKit
import Foundation

/// Tells the phone that a session needs the user, also while the page is closed (Web Push, through Apple's service on an
/// iPhone, Google's on Android, Mozilla's for Firefox).
///
/// The message is empty. The push service learns that this Mac nudged that phone, and when; not which session, what
/// about, or how many. The phone's own page, already on it, writes the words (`PhonePage.worker`).
public final class PhonePush: @unchecked Sendable {
    struct Record: Codable { var key: Data; var phones: [String] }
    static let limit = 5

    private let file: URL
    private let lock = NSLock()
    private let post: @Sendable (URLRequest) async -> Int

    /// `post` sends a request and gives its status; 0 when there was no answer.
    public init(file: URL, post: @escaping @Sendable (URLRequest) async -> Int = PhonePush.send) { self.file = file; self.post = post }

    public static let send: @Sendable (URLRequest) async -> Int = { r in
        let s = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        return ((try? await s.data(for: r))?.1 as? HTTPURLResponse)?.statusCode ?? 0
    }
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }

    /// The address the phone gave is one the Mac will call by itself, so only the phones' own push services are taken.
    static func allowed(_ endpoint: String) -> URL? {
        guard endpoint.utf8.count <= 1000, let c = URLComponents(string: endpoint), c.scheme == "https", c.user == nil, c.password == nil, c.port == nil,
              let host = c.host?.lowercased(), host == "web.push.apple.com" || host.hasSuffix(".push.apple.com") || host == "fcm.googleapis.com" || host == "updates.push.services.mozilla.com",
              c.path.count > 1 else { return nil }
        return c.url
    }

    private func read() -> Record? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } }
    private func write(_ r: Record) -> Bool {
        guard let d = try? JSONEncoder().encode(r) else { return false }
        let next = file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".new")
        unlink(next.path)
        guard FileManager.default.createFile(atPath: next.path, contents: d, attributes: [.posixPermissions: 0o600]) else { return false }
        return rename(next.path, file.path) == 0
    }
    private func own() -> (Record, P256.Signing.PrivateKey)? {
        if let r = read(), let k = try? P256.Signing.PrivateKey(rawRepresentation: r.key) { return (r, k) }
        let k = P256.Signing.PrivateKey(), r = Record(key: k.rawRepresentation, phones: [])
        return write(r) ? (r, k) : nil
    }

    /// The public key a phone subscribes with: it then takes nudges from this Mac only.
    public var publicKey: String? { lock.withLock { own().map { Self.url64($0.1.publicKey.x963Representation) } } }
    public var isOn: Bool { lock.withLock { !(read()?.phones.isEmpty ?? true) } }
    public func has(_ endpoint: String) -> Bool { lock.withLock { read()?.phones.contains(endpoint) ?? false } }

    public func add(_ endpoint: String) -> Bool {
        guard Self.allowed(endpoint) != nil else { return false }
        return lock.withLock {
            guard var (r, _) = own() else { return false }
            r.phones.removeAll { $0 == endpoint }
            r.phones = Array((r.phones + [endpoint]).suffix(Self.limit))
            return write(r)
        }
    }
    public func remove(_ endpoint: String) {
        lock.withLock { guard var r = read() else { return }; r.phones.removeAll { $0 == endpoint }; _ = write(r) }
    }
    public func removeAll() { lock.withLock { guard var r = read() else { return }; r.phones = []; _ = write(r) } }

    /// Nudges every phone. Gives each one's status; a phone Apple no longer knows is forgotten.
    @discardableResult
    public func nudge(now: Date = Date()) async -> [Int] {
        guard let (r, key) = lock.withLock({ own() }) else { return [] }
        var out: [Int] = []
        for phone in r.phones {
            guard let url = Self.allowed(phone), let request = Self.request(url, key: key, now: now) else { continue }
            let status = await post(request)
            out.append(status)
            if status == 404 || status == 410 { remove(phone) }
        }
        return out
    }

    static func request(_ url: URL, key: P256.Signing.PrivateKey, now: Date) -> URLRequest? {
        guard let host = url.host, let token = token(for: "https://" + host, key: key, now: now) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.httpBody = Data()
        r.setValue("vapid t=\(token), k=\(url64(key.publicKey.x963Representation))", forHTTPHeaderField: "Authorization")
        // Kept for an hour when the phone is off; a newer one takes the place of one still waiting.
        r.setValue("3600", forHTTPHeaderField: "TTL")
        r.setValue("high", forHTTPHeaderField: "Urgency")
        r.setValue("clockoffice", forHTTPHeaderField: "Topic")
        r.setValue("ClockOffice", forHTTPHeaderField: "User-Agent")
        return r
    }
    /// Says who sends it (RFC 8292). The contact it must name is the project's kind of address, not the user's.
    static func token(for audience: String, key: P256.Signing.PrivateKey, now: Date) -> String? {
        let head = url64(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8))
        guard let claims = try? JSONSerialization.data(withJSONObject: ["aud": audience, "exp": Int(now.timeIntervalSince1970) + 3600, "sub": "mailto:clockoffice@example.com"] as [String: Any], options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        let words = head + "." + url64(claims)
        return (try? key.signature(for: Data(words.utf8))).map { words + "." + url64($0.rawRepresentation) }
    }
    static func url64(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// When a nudge is due: a session has asked, and the user has not been at this Mac since.
public struct PhoneNudge: Sendable {
    /// The Mac has not been touched for this long: the user is away.
    static let away: TimeInterval = 120
    /// A question that came up this shortly before the last touch may not have been seen.
    static let missed: TimeInterval = 30
    static let apart: TimeInterval = 60
    private var told: Set<String> = []
    private var last: Date = .distantPast
    public init() {}

    /// Questions the user has had in front of them on the phone: no nudge for those.
    public mutating func saw(_ keys: [String]) { told.formUnion(keys) }

    /// `asking`: what each question is known by, and since when. `idle`: seconds since the Mac was touched.
    public mutating func due(_ asking: [(key: String, since: Date)], idle: TimeInterval, now: Date) -> Bool {
        told.formIntersection(asking.map(\.key))
        guard idle >= Self.away else { return false }
        let left = now.addingTimeInterval(-idle - Self.missed)
        let new = asking.filter { $0.since >= left && !told.contains($0.key) }
        guard !new.isEmpty, now.timeIntervalSince(last) >= Self.apart else { return false }
        told.formUnion(new.map(\.key)); last = now
        return true
    }
}

extension PhonePage {
    /// Runs on the phone by itself. An empty nudge becomes a notice without a name or a word from any session; and
    /// when the Mac cannot be reached, the icon opens on a plain line that says so. Of the Mac's answers it keeps the bare page only.
    static let worker = #"""
    "use strict";
    self.addEventListener("activate", (e) => e.waitUntil(self.clients.claim()));
    self.addEventListener("push", (e) => e.waitUntil(
      self.registration.showNotification("A session needs you", { body: "Open ClockOffice to answer.", tag: "needs-you", renotify: true, icon: "/icon.png" })));
    self.addEventListener("notificationclick", (e) => {
      e.notification.close();
      e.waitUntil(self.clients.matchAll({ type: "window" }).then((open) => open.length ? open[0].focus() : self.clients.openWindow("/")));
    });
    const away = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover"><meta http-equiv="refresh" content="6"><title>ClockOffice</title>
    <style>:root{color-scheme:light dark}body{margin:0;min-height:100dvh;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:22px;padding:24px;box-sizing:border-box;text-align:center;font:17px/1.4 -apple-system,system-ui;background:#FBF7F8;color:#1D1D1F}
    p{margin:0;max-width:300px}a{color:inherit;font-weight:600;text-decoration:none;padding:12px 24px;border-radius:24px;background:rgba(127,127,127,.16)}@media(prefers-color-scheme:dark){body{background:#262426;color:#F5F5F7}}</style>
    <p>Can’t reach your Mac. It may be asleep, or Tailscale or ClockOffice is off.</p><a href="/">Try again</a></html>`;
    // The page itself is kept, as it was sent last: it holds no word from any session. So the icon opens on it at once,
    // also when the Mac sleeps, and the page says what is the matter (`lost`). A newer one from the Mac takes its place.
    const shell = "clockoffice-page";
    const keep = async (r) => { if (r.ok && r.type === "basic" && !r.redirected) await (await caches.open(shell)).put("/", r.clone()); return r; };
    const after = (ms) => new Promise((_, no) => setTimeout(() => no(new Error("slow")), ms));
    self.addEventListener("install", (e) => e.waitUntil(fetch("/", { cache: "no-store" }).then(keep).catch(() => {}).then(() => self.skipWaiting())));
    self.addEventListener("fetch", (e) => {
      if (e.request.mode !== "navigate" || new URL(e.request.url).pathname !== "/") return;
      const fresh = fetch(e.request).then(keep);
      e.waitUntil(fresh.catch(() => {}));
      e.respondWith((async () => {
        const had = await caches.match("/", { cacheName: shell });
        const r = await Promise.race([fresh, after(had ? 1500 : 8000)]).catch(() => null);
        return r && (r.ok || !had) ? r : had || new Response(away, { headers: { "Content-Type": "text/html; charset=utf-8" } });
      })());
    });
    """#
}

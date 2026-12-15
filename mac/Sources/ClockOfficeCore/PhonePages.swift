import Foundation
import Network
import Security
import UniformTypeIdentifiers

/// Shows the phone a page a session opened on this Mac, at an address of its own.
///
/// Its own port, never the phone page's: whatever runs in such a page must not be able to allow a request or send a
/// reply there. A browser keeps two ports apart as two origins; cookies it does not, so ClockOffice's are never passed
/// on and never taken from a page.
///
/// One page at a time, the one last tapped, and only while the phone is unlocked. The phone gets in with a ticket that
/// works once, within half a minute. Each page tapped gets a port of its own, and the one before closes: a page still
/// open in another tab can't read the next one. A page file is shown sandboxed, as an origin of no one: it can't read
/// the other files of its folder.
final class PhonePages: @unchecked Sendable {
    static let cookie = "__Host-clockoffice-page"
    static let headLimit = 65_536, bodyLimit = 25 * 1_048_576, openLimit = 24, fileLimit = 300 * 1_048_576

    private struct Ticket { var id: String, page: LocalPage, unlock: String, at: DispatchTime }
    private struct Shown { var key: String, page: LocalPage, unlock: String }

    private let gate: PhoneGate
    /// Whether the phone may do more than look: without it a page is only read.
    private let mayAct: @Sendable () -> Bool
    private let lock = NSLock()
    private var host = "", address = "", ticket: Ticket?, shown: Shown?
    private var expected: Set<UInt16> = []
    private var open = 0
    private var listener: NWListener?
    private var line: PhoneLine?
    private var secure = true
    /// What a new port for the next page is opened with.
    private var me: Tailnet.Me?, inner: UInt16 = 0, admit: @Sendable (String) -> Bool = { _ in false }

    init(gate: PhoneGate, mayAct: @escaping @Sendable () -> Bool) { self.gate = gate; self.mayAct = mayAct }
    deinit { stop() }

    var isOn: Bool { lock.withLock { listener != nil } }

    // MARK: Open and close

    /// Opens the door on 127.0.0.1 that pages come through. Only tests go without `identity`: then the door itself is the
    /// address, the same for every page.
    func start(me: Tailnet.Me, identity: SecIdentity?, admit: @escaping @Sendable (String) -> Bool) throws {
        stop()
        let params: NWParameters
        if let identity, let sec = sec_identity_create(identity) {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            params = NWParameters(tls: tls)
        } else if identity == nil, me.address == "127.0.0.1" { params = .tcp } else { throw Tailnet.Problem("The phone page's certificate can't be used.") }
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let l = try NWListener(using: params), ready = DispatchSemaphore(value: 0)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) ?? c.cancel() }
        l.stateUpdateHandler = { if case .setup = $0 { return }; ready.signal() }
        l.start(queue: .global(qos: .userInitiated))
        _ = ready.wait(timeout: .now() + 3)
        guard case .ready = l.state, let inner = l.port?.rawValue else { l.cancel(); throw Tailnet.Problem("Pages of this Mac can't be shown on the phone right now.") }
        lock.withLock {
            listener = l; secure = identity != nil; self.me = me; self.inner = inner; self.admit = admit; address = me.host; expected = []
            host = secure ? "" : "\(me.host):\(inner)"
        }
    }

    /// A port of its own for the page about to be shown, on the Tailscale address; the one before closes, and with it
    /// whatever the page before still had open.
    private func newLine() throws -> String {
        let (me, inner, admit) = lock.withLock { (me, inner, admit) }
        guard let me else { throw Tailnet.Problem("Pages of this Mac can't be shown on the phone right now.") }
        // A page that stays in touch with its server (to show a change at once) is let, until the phone locks.
        let made = try PhoneLine(address: me.address, port: 0, door: inner, life: PhoneGate.unlockSeconds + 30, idle: PhoneGate.unlockSeconds + 30, admit: admit) { [weak self] from, _ in
            guard let self else { return }
            self.lock.withLock { if self.expected.count > 500 { self.expected = [] }; _ = self.expected.insert(from) }
        }
        let old = lock.withLock { () -> PhoneLine? in defer { line = made; host = "\(me.host):\(made.port)"; shown = nil; expected = [] }; return line }
        old?.close()
        return lock.withLock { host }
    }

    func stop() {
        let (l, n) = lock.withLock { () -> (NWListener?, PhoneLine?) in
            defer { listener = nil; line = nil; ticket = nil; shown = nil }
            return (listener, line)
        }
        n?.close(); l?.cancel()
    }

    // MARK: Who sees what

    /// An address that opens this page once, for the phone that is unlocked right now. Nil: pages are not on offer.
    func address(for page: LocalPage, unlock: String) -> String? {
        guard lock.withLock({ listener != nil }) else { return nil }
        let at: String
        if lock.withLock({ secure }) { guard let made = try? newLine() else { return nil }; at = made } else { at = lock.withLock { host } }
        return lock.withLock {
            let id = Self.secret()
            ticket = Ticket(id: id, page: page, unlock: unlock, at: .now())
            return "\(secure ? "https" : "http")://\(at)/__clockoffice/\(id)"
        }
    }
    private static func secret() -> String { (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

    /// The page this key may see now.
    private func page(_ key: String?) -> LocalPage? {
        guard let key, let s = lock.withLock({ shown }), s.key == key, gate.left(s.unlock) != nil else { return nil }
        return s.page
    }

    /// Where a page starts, seen from the phone. A page file's address carries its key: sandboxed, it sends no cookie.
    static func start(of page: LocalPage, key: String = "") -> String {
        switch page {
        case .web(let u):
            guard let c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return "/" }
            // Never "//…": that would name another site.
            return "/" + c.percentEncodedPath.drop { $0 == "/" } + (c.percentEncodedQuery.map { "?" + $0 } ?? "") + (c.percentEncodedFragment.map { "#" + $0 } ?? "")
        case .file(let p):
            return (key.isEmpty ? "/" : "/\(key)/") + ((p as NSString).lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-_."))) ?? "")
        }
    }

    // MARK: A request

    struct Head {
        var method: String, target: String, fields: [(name: String, value: String)]
        func all(_ name: String) -> [String] { fields.filter { $0.name.lowercased() == name }.map(\.value) }
        subscript(_ name: String) -> String? { let a = all(name); return a.count == 1 ? a[0] : nil }
    }
    static func head(_ text: String) -> Head? {
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/"), ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"].contains(first[0]) else { return nil }
        guard let f = fields(lines) else { return nil }
        return Head(method: first[0], target: first[1], fields: f)
    }
    static func fields(_ lines: [String]) -> [(name: String, value: String)]? {
        var out: [(name: String, value: String)] = []
        for l in lines {
            guard let colon = l.firstIndex(of: ":"), colon != l.startIndex, !l[..<colon].contains(where: \.isWhitespace),
                  !l.unicodeScalars.contains(where: { $0.value < 32 && $0 != "\t" }) else { return nil }
            out.append((String(l[..<colon]), l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
        }
        return out
    }
    static func key(_ header: String?) -> String? {
        let mine = (header ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix(cookie + "=") }
        return mine.count == 1 ? String(mine[0].dropFirst(cookie.count + 1)) : nil
    }
    private static func ours(_ cookie: String) -> Bool { cookie.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("__host-clockoffice") }

    private func accept(_ c: NWConnection) {
        guard case .hostPort(_, let from) = c.endpoint,
              lock.withLock({ !secure || expected.remove(from.rawValue) != nil }),
              lock.withLock({ () -> Bool in guard open < Self.openLimit else { return false }; open += 1; return true }) else { c.cancel(); return }
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed: c.cancel()
            case .cancelled: c.stateUpdateHandler = nil; self?.lock.withLock { self?.open -= 1 }
            default: break
            }
        }
        c.start(queue: .global(qos: .userInitiated))
        let late = DispatchWorkItem { c.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: late)
        read(c, Data(), late)
    }

    private func read(_ c: NWConnection, _ soFar: Data, _ late: DispatchWorkItem) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, error == nil else { c.cancel(); return }
            let buf = soFar + (data ?? Data())
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                late.cancel()
                guard let h = String(data: buf[..<end.lowerBound], encoding: .utf8).flatMap(Self.head) else { return self.say(c, 400, "That didn't work.") }
                self.handle(c, h, Data(buf[end.upperBound...]))
            } else if done || buf.count > Self.headLimit { c.cancel() } else { self.read(c, buf, late) }
        }
    }

    private func handle(_ c: NWConnection, _ h: Head, _ rest: Data) {
        let host = lock.withLock { self.host }
        guard h["host"]?.lowercased() == host else { return say(c, 403, "That didn't work.") }
        if h.target.hasPrefix("/__clockoffice/") {
            let id = String(h.target.dropFirst("/__clockoffice/".count))
            let t = lock.withLock { () -> Ticket? in
                guard h.method == "GET", let t = ticket, t.id == id else { return nil }
                ticket = nil
                return t
            }
            guard let t, t.at + 30 > .now(), gate.left(t.unlock) != nil else { return say(c, 403, "This link has run out. Go back to ClockOffice and open the page again.") }
            let key = Self.secret()
            lock.withLock { shown = Shown(key: key, page: t.page, unlock: t.unlock) }
            return send(c, 303, [("Location", Self.start(of: t.page, key: key)), ("Set-Cookie", "\(Self.cookie)=\(key); Path=/; Max-Age=\(Int(PhoneGate.unlockSeconds)); Secure; HttpOnly; SameSite=Strict")])
        }
        // A page file: its key is in the address. A page this Mac serves: in the cookie, as its own paths can't change.
        var key = Self.key(h["cookie"]), target = h.target
        if let s = lock.withLock({ shown }), case .file = s.page {
            key = target.hasPrefix("/\(s.key)/") ? s.key : nil
            target = String(target.dropFirst(s.key.count + 1))
        }
        guard let page = page(key) else { return say(c, 401, "Locked. Go back to ClockOffice, unlock it, and open the page again.") }
        // Only the page itself, or a tap that opens it: never another page on the phone, the one shown before included.
        if case .web = page, let site = h["sec-fetch-site"], !["same-origin", "none"].contains(site),
           !(site == "same-site" && h.method == "GET" && h["sec-fetch-mode"] == "navigate" && (h["sec-fetch-dest"] ?? "document") == "document") {
            return say(c, 403, "That didn't work.")
        }
        // A helper a page installs would stay on the phone, between it and the next page shown here.
        guard h["service-worker"] == nil else { return say(c, 404, "Not here.") }
        let looking = ["GET", "HEAD", "OPTIONS"].contains(h.method) && h["upgrade"] == nil
        // Another site on the phone must not send anything to this Mac in the user's name.
        if !looking, h["origin"]?.lowercased() != "https://" + host, secure { return say(c, 403, "That didn't work.") }
        guard looking || mayAct() else { return say(c, 403, "Answering from the phone is off, so this page can only be looked at.") }
        switch page {
        case .file(let p): guard looking else { return say(c, 405, "Not here.") }; serve(c, h, target, p)
        case .web(let u): pass(c, h, rest, to: u, key: key)
        }
    }

    // MARK: A page file

    /// What a page may bring along from its own folder.
    private static let parts: Set<String> = ["html", "htm", "css", "js", "mjs", "svg", "png", "jpg", "jpeg", "gif", "webp", "avif", "ico", "heic",
                                             "woff", "woff2", "ttf", "otf", "mp4", "mov", "webm", "mp3", "m4a", "wav", "pdf", "vtt"]

    /// The file a request means: the page itself, or something a page is made of, in its folder or below. From a folder
    /// that holds everything (the home folder, Downloads, the desktop) only the page itself.
    static func file(_ target: String, of page: String, home: String = NSHomeDirectory()) -> String? {
        guard let path = URLComponents(string: "http://page" + target)?.path, !path.contains("\0") else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        let root = URL(fileURLWithPath: page).deletingLastPathComponent().resolvingSymlinksInPath().path
        if parts.count == 1, parts[0] == (page as NSString).lastPathComponent { return page }
        let base = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        let broad = root == base || (root as NSString).deletingLastPathComponent == base || (!root.hasPrefix(base + "/") && root.split(separator: "/").count < 3)
        guard !broad, !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") || $0.contains("/") }) else { return nil }
        let real = URL(fileURLWithPath: root + "/" + parts.joined(separator: "/")).resolvingSymlinksInPath().path
        guard real.hasPrefix(root + "/"), !real.dropFirst(root.count).contains("/."), Self.parts.contains((real as NSString).pathExtension.lowercased()) else { return nil }
        return real
    }

    private func serve(_ c: NWConnection, _ h: Head, _ target: String, _ page: String) {
        // As for a page opened as a file on the Mac: its pictures and scripts load, but it can't read files with a script.
        guard h["sec-fetch-dest"] != "empty", let p = Self.file(target, of: page) else { return say(c, 404, "Not here.") }
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &dir), !dir.boolValue,
              let data = try? Data(contentsOf: URL(fileURLWithPath: p), options: .mappedIfSafe), data.count <= Self.fileLimit else { return say(c, 404, "This page isn't on your Mac any more.") }
        let ext = (p as NSString).pathExtension.lowercased()
        var type = ["js": "text/javascript", "mjs": "text/javascript", "htm": "text/html", "html": "text/html", "css": "text/css"][ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        // A page without its own note of it is written in UTF-8 these days; if it has one, that stands.
        if type.hasPrefix("text/"), !(type == "text/html" && data.prefix(2048).range(of: Data("charset".utf8)) != nil) { type += "; charset=utf-8" }
        // An origin of no one: a frame or a picture of another file of the folder can't be read from the page.
        var fields = [("Content-Type", type), ("Accept-Ranges", "bytes"),
                      ("Content-Security-Policy", "sandbox allow-scripts allow-forms allow-modals allow-popups allow-popups-to-escape-sandbox allow-downloads")]
        // A film is asked for in pieces.
        if let r = h["range"], r.hasPrefix("bytes="), !r.contains(",") {
            let ends = r.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard ends.count == 2, data.count > 0 else { return say(c, 416, "Not here.") }
            let from = ends[0].isEmpty ? max(0, data.count - max(0, Int(ends[1]) ?? 0)) : Int(ends[0]) ?? -1
            let to = min(ends[0].isEmpty ? data.count - 1 : Int(ends[1]) ?? data.count - 1, data.count - 1)
            guard from >= 0, from <= to else { return say(c, 416, "Not here.") }
            fields.append(("Content-Range", "bytes \(from)-\(to)/\(data.count)"))
            return send(c, 206, fields, data.subdata(in: from..<(to + 1)), bare: h.method == "HEAD")
        }
        send(c, 200, fields, data, bare: h.method == "HEAD")
    }

    // MARK: A page this Mac serves

    private func pass(_ c: NWConnection, _ h: Head, _ rest: Data, to page: URL, key: String?) {
        let port = page.port ?? 80, shownHost = page.host ?? "localhost", local = page.port.map { "\(shownHost):\($0)" } ?? shownHost
        let name = shownHost.hasPrefix("127.") ? shownHost : shownHost == "0.0.0.0" ? "127.0.0.1" : ["::1", "[::1]"].contains(shownHost) ? "::1" : "localhost"
        let mine = lock.withLock { host }
        var length = 0
        if let said = h["content-length"] { guard let n = Int(said), n >= 0, n <= Self.bodyLimit else { return say(c, 413, "That is too much at once.") }; length = n }
        guard h.all("transfer-encoding").isEmpty, h.all("content-length").count <= 1, rest.count <= length || h["upgrade"] != nil else { return say(c, 400, "That didn't work.") }
        let upgrade = h["upgrade"]?.lowercased() == "websocket"
        func home(_ v: String) -> String { v.hasPrefix("https://" + mine) ? "http://" + local + v.dropFirst(("https://" + mine).count) : v }
        var out = "\(h.method) \(h.target) HTTP/1.1\r\nHost: \(local)\r\n"
        let dropped: Set<String> = ["host", "connection", "keep-alive", "upgrade", "proxy-connection", "te", "trailer", "expect", "cookie"]
        for (n, v) in h.fields where !dropped.contains(n.lowercased()) { out += "\(n): \(["origin", "referer"].contains(n.lowercased()) ? home(v) : v)\r\n" }
        let cookies = h.all("cookie").flatMap { $0.split(separator: ";") }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !Self.ours($0) }
        if !cookies.isEmpty { out += "Cookie: \(cookies.joined(separator: "; "))\r\n" }
        out += upgrade ? "Connection: Upgrade\r\nUpgrade: websocket\r\n\r\n" : "Connection: close\r\n\r\n"

        let up = NWConnection(host: NWEndpoint.Host(name), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        let end: @Sendable () -> Void = { up.cancel(); c.cancel() }
        // It ends with the unlock, whatever it is doing.
        let left = lock.withLock({ shown }).flatMap { gate.left($0.unlock) } ?? 0
        DispatchQueue.global().asyncAfter(deadline: .now() + left + 1, execute: end)
        let once = Once()
        let gone: @Sendable () -> Void = { [weak self] in guard once.first() else { return }; up.cancel(); self?.say(c, 502, "This page isn't running on your Mac any more. Ask the session to open it again.") }
        up.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard let self, once.first() else { return }
                up.send(content: Data(out.utf8) + rest, completion: .contentProcessed { _ in })
                if upgrade || rest.count < length { self.pump(c, up, key, left: upgrade ? .max : length - rest.count, end: end) }
                self.answer(c, up, key, Data(), local: local, upgrade: upgrade, head: h.method == "HEAD", end: end)
            case .waiting, .failed: gone()
            default: break
            }
        }
        up.start(queue: .global(qos: .userInitiated))
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: gone)
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func first() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    /// Reads the head of what the page's server says, and puts it in order for the phone.
    private func answer(_ c: NWConnection, _ up: NWConnection, _ key: String?, _ soFar: Data, local: String, upgrade: Bool, head: Bool, end: @escaping @Sendable () -> Void) {
        up.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, error == nil else { return end() }
            let buf = soFar + (data ?? Data())
            guard let stop = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if done || buf.count > Self.headLimit { up.cancel(); return self.say(c, 502, "This page gave no answer.") }
                return self.answer(c, up, key, buf, local: local, upgrade: upgrade, head: head, end: end)
            }
            let rest = Data(buf[stop.upperBound...])
            guard let text = String(data: buf[..<stop.lowerBound], encoding: .utf8) ?? String(data: buf[..<stop.lowerBound], encoding: .isoLatin1),
                  let r = Self.reply(text, local: local, upgrade: upgrade) else { up.cancel(); return self.say(c, 502, "This page gave no answer.") }
            // "Wait, more to come": the real answer follows.
            if (100..<200).contains(r.status), r.status != 101 { return self.answer(c, up, key, rest, local: local, upgrade: upgrade, head: head, end: end) }
            guard self.page(key) != nil else { return end() }
            c.send(content: Data(r.text.utf8) + rest, completion: .contentProcessed { e in
                if e != nil { return end() }
                if done { c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in end() }) } else { self.pump(up, c, key, left: .max, end: end) }
            })
        }
    }

    static func reply(_ text: String, local: String, upgrade: Bool) -> (status: Int, text: String)? {
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", maxSplits: 2).map(String.init)
        guard first.count >= 2, first[0].hasPrefix("HTTP/1."), let status = Int(first[1]), (100..<600).contains(status), let f = fields(lines), status != 101 || upgrade else { return nil }
        var out = "HTTP/1.1 \(status) \(first.count > 2 ? first[2] : "")\r\n"
        // What would reach past this page: the phone page shares its host name, and so some of the browser's settings.
        let dropped: Set<String> = ["connection", "keep-alive", "upgrade", "cache-control", "expires", "strict-transport-security", "clear-site-data", "alt-svc", "service-worker-allowed", "referrer-policy", "nel", "report-to"]
        for (n, v) in f {
            let name = n.lowercased()
            if dropped.contains(name) || (name == "set-cookie" && ours(v)) { continue }
            var v = v
            if name == "location", let u = URL(string: v), let h = u.host, LocalPage.web(v) != nil, (u.port.map { "\(h):\($0)" } ?? h).lowercased() == local.lowercased() { v = start(of: .web(u)) }
            out += "\(n): \(v)\r\n"
        }
        return (status, out + "Cache-Control: no-store\r\nReferrer-Policy: same-origin\r\n" + (status == 101 ? "Connection: Upgrade\r\nUpgrade: websocket\r\n\r\n" : "Connection: close\r\n\r\n"))
    }

    /// Passes bytes on, as long as the phone is unlocked and still on this page. `left`: how many, at most.
    private func pump(_ from: NWConnection, _ to: NWConnection, _ key: String?, left: Int, end: @escaping @Sendable () -> Void) {
        from.receive(minimumIncompleteLength: 1, maximumLength: min(262_144, left)) { [weak self] data, _, done, error in
            guard let self, error == nil, self.page(key) != nil else { return end() }
            let n = data?.count ?? 0
            to.send(content: data, contentContext: done && left == .max ? .finalMessage : .defaultMessage, isComplete: done && left == .max, completion: .contentProcessed { e in
                if e != nil || done { return end() }
                if left == .max || left - n > 0 { self.pump(from, to, key, left: left == .max ? .max : left - n, end: end) }
            })
        }
    }

    // MARK: Words of its own

    private func say(_ c: NWConnection, _ status: Int, _ words: String) {
        let page = """
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>ClockOffice</title>
        <style>:root{color-scheme:light dark}body{font:17px/1.4 -apple-system,system-ui,sans-serif;margin:0;min-height:100vh;display:grid;place-items:center}p{max-width:300px;margin:24px;text-align:center}</style><p>\(words)</p></html>
        """
        send(c, status, [("Content-Type", "text/html; charset=utf-8"), ("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'")], Data(page.utf8))
    }
    private func send(_ c: NWConnection, _ status: Int, _ fields: [(String, String)], _ body: Data = Data(), bare: Bool = false) {
        let all = fields + [("Content-Length", "\(body.count)"), ("Connection", "close"), ("Cache-Control", "no-store"), ("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "same-origin")]
        let head = "HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")\r\n" + all.map { "\($0.0): \($0.1)\r\n" }.joined() + "\r\n"
        c.send(content: Data(head.utf8) + (bare ? Data() : body), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}

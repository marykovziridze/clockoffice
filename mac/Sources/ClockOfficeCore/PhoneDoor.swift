import CryptoKit
import Foundation
import Network
import Security

/// The phone page's own door, apart from the app's local one (`SnapshotServer`), which has no lock and must never
/// be shared. It speaks TLS with the page's own certificate, and is reached only through `PhoneLine`, which listens on
/// this Mac's address in the user's Tailscale network.
///
/// Answering is a switch of its own on the Mac, off at first: until then the phone can only look. An answer is
/// handed to the app (`act`), which carries it out with the same checks as a click in its own window.
/// A caller is let in only from a device signed in with the user's own Tailscale login (Tailscale says whose device an
/// address is), and answered only when it came for this Mac's own name. Past that, words from a session need the
/// passcode.
public final class PhoneDoor: @unchecked Sendable {
    public struct Request: Sendable {
        public var method: String, path: String, query: [String: String], headers: [String: String], body: Data
    }
    public struct Response: Sendable {
        public var status: Int, type: String, body: Data, headers: [(String, String)]
        init(_ status: Int, _ type: String = "application/json", _ body: Data = Data("{}".utf8), headers: [(String, String)] = []) {
            self.status = status; self.type = type; self.body = body; self.headers = headers
        }
        static func json<T: Encodable>(_ value: T, status: Int = 200, headers: [(String, String)] = []) -> Response {
            Response(status, "application/json", (try? JSONEncoder().encode(value)) ?? Data("{}".utf8), headers: headers)
        }
    }

    /// What the phone is told about a session: what its row shows, nothing else (no process, folder or link).
    struct Row: Codable, Equatable {
        var id: String, project: String, title: String, tool: String, state: String
        var since: Double
        var line: String, question: String?
        var limited: Bool
        /// The question as it stands, to send back with an answer to it.
        var mark: String
        var options: [String], canType: Bool, why: String?, ask: PhoneAsk?, link: String?
        /// The model it runs on and how full its context is (percent), when the status line has told.
        var model: String? = nil, context: Int? = nil, canStop: Bool? = nil
    }
    /// The plan's limits. `on`: the user switched "Show usage and model" on. Times are sent as they are: the phone may be
    /// in another time zone.
    public struct Usage: Codable, Equatable, Sendable {
        public struct Window: Codable, Equatable, Sendable { public var percent: Double, resets: Double? }
        public var on: Bool, session: Window?, week: Window?, at: Double?
        var models: [String: String] = [:], contexts: [String: Int] = [:]
        enum CodingKeys: String, CodingKey { case on, session, week, at }
        public init(on: Bool = false, limits: UsageLimits? = nil, models: [String: String] = [:], contexts: [String: Int] = [:]) {
            self.on = on; self.models = models; self.contexts = contexts
            guard on, let limits else { return }
            session = limits.sessionPercent.map { Window(percent: $0, resets: limits.sessionResets?.timeIntervalSince1970) }
            week = limits.weekPercent.map { Window(percent: $0, resets: limits.weekResets?.timeIntervalSince1970) }
            at = limits.at.timeIntervalSince1970
        }
    }
    /// `pages`: the names of pages on this Mac that go with it; nil when pages can't be opened on the phone.
    struct Said: Codable, Equatable { var id: String, you: Bool, text: String, pictures: Int, at: Double?, pages: [String]? = nil, looks: [Look]? = nil }
    /// A picture Claude named or looked at: what the phone asks for it by (another one once the file changes), and its shape.
    public struct Look: Codable, Equatable, Sendable { public var k: String, w: Int, h: Int }
    /// `digits`: how long the passcode is (0: not known), so the page can draw that many dots, as the phone's own lock does.
    struct State: Codable { var unlocked: Bool, left: Double, blocked: Bool, digits: Int }

    public let gate: PhoneGate
    private let conversation: @Sendable (Session, Int) -> [Turn]
    private let icon: Data?
    private let lock = NSLock()
    private var me: Tailnet.Me?
    private var port: UInt16 = 0
    /// Whose device an address is, asked of Tailscale; kept a minute, so not every request asks.
    private let who: @Sendable (String) -> String?
    private var known: [String: (mine: Bool, at: DispatchTime)] = [:]
    /// Told when an open door stops listening by itself.
    public var onLost: (@Sendable () -> Void)?
    private var sessions: [Session] = []
    private var limited = false
    private var usage = Usage()
    private var looked: Date = .distantPast
    /// When the list last went to a phone that shows it: a page that is hidden does not ask.
    public var lastLook: Date { lock.withLock { looked } }
    private var choices: [String: PhoneChoice] = [:]
    private var answering = false
    private var listener: NWListener?
    private var line: PhoneLine?
    /// Reached through the line, with a certificate: always, but in some tests.
    private var secure = true
    /// The local ports calls passed on by the line come from; nobody else gets in.
    private var expected: [UInt16: String] = [:]
    /// Told the address of a device that opened the page: it trusts the page's certificate, or it would not get this far.
    public var onVisit: (@Sendable (String) -> Void)?
    private var open = 0
    /// Told when the phone unlocks or a passcode is wrong, for the record on this Mac.
    public var onEvent: (@Sendable (String) -> Void)?

    /// Carries out what the phone asked; calls back with what went wrong, or nil. Nil: the phone can only look.
    /// Takes files that go along with a message; nil: not offered.
    public var files: PhoneFiles?
    /// The pictures of the messages this phone was given, by session and message: only those can be asked for.
    private var pictures: [String: [String]] = [:]
    /// The same for Claude's pictures and those among the changes, by the name the phone was given.
    private var looks: [String: String] = [:], shapes: [String: Look] = [:]
    /// What is changed in a folder, read a moment ago.
    private var changes: [String: (Changes?, DispatchTime)] = [:]
    static let looksPerTurn = 12
    /// Shows pages of this Mac on the phone, at an address of their own.
    private var pages: PhonePages?
    /// What can be opened from the messages this phone was given: their pages, and the words a link has to be in.
    private var openable: [String: (pages: [LocalPage], text: String)] = [:]
    /// Notifications for the phone; nil: not offered.
    public var push: PhonePush?
    public var act: (@Sendable (PhoneAct, @escaping @Sendable (String?) -> Void) -> Void)?

    public init(gate: PhoneGate, icon: Data?, who: @escaping @Sendable (String) -> String? = { Tailnet.login(at: $0) },
                conversation: @escaping @Sendable (Session, Int) -> [Turn]) {
        self.who = who; self.gate = gate; self.icon = icon; self.conversation = conversation
    }

    public func update(_ sessions: [Session], choices: [String: PhoneChoice] = [:], answering: Bool = false, limited: Bool, usage: Usage = Usage()) {
        lock.withLock { self.usage = usage; self.sessions = sessions; self.choices = choices; self.answering = answering; self.limited = limited }
    }

    // MARK: Answers

    /// The prefix makes the phone itself insist: sent back only over this https address, never to a plain http one.
    static let cookie = "__Host-clockoffice"

    /// The name a request came for, when it is this Mac's own. Asked before the rest of a request is waited for.
    private func admitted(_ headers: [String: String]) -> String? {
        let (me, port) = lock.withLock { (self.me, self.port) }
        guard let me, let host = headers["host"]?.lowercased(), host == "\(me.host):\(port)" else { return nil }
        return host
    }

    public func answer(_ r: Request) -> Response {
        guard lock.withLock({ me }) != nil else { return Response(503) }
        guard let host = admitted(r.headers) else { return Response(403) }

        if r.method == "GET" {
            switch r.path {
            case "/": return Response(200, "text/html; charset=utf-8", Data(PhonePage.whole.utf8))
            case "/app.css": return Response(200, "text/css; charset=utf-8", Data(PhonePage.css.utf8))
            case "/app.js": return Response(200, "text/javascript; charset=utf-8", Data(PhonePage.js.utf8))
            case "/sw.js": return Response(200, "text/javascript; charset=utf-8", Data(PhonePage.worker.utf8))
            case "/manifest.webmanifest": return Response(200, "application/manifest+json", Data(PhonePage.manifest.utf8))
            case "/icon.png": return icon.map { Response(200, "image/png", $0) } ?? Response(404)
            default: break
            }
        }
        // Another website open on the phone cannot send this header here, so it can neither try passcodes nor lock.
        guard r.path.hasPrefix("/api/"), r.headers["x-clockoffice"] == "phone",
              r.headers["origin"].map({ $0.lowercased() == "https://" + host }) ?? (r.method == "GET") else { return Response(404) }
        let token = Self.cookie(r.headers["cookie"])
        switch (r.method, r.path) {
        case ("GET", "/api/state"):
            let left = gate.left(token)
            return .json(State(unlocked: left != nil, left: left ?? 0, blocked: gate.isBlocked, digits: gate.length ?? 0))
        case ("POST", "/api/unlock"):
            guard let code = ((try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any])?["passcode"] as? String else { return Response(400) }
            return unlock(code)
        case ("POST", "/api/lock"):
            // Only the phone that is unlocked can lock itself; the Mac's menu always can.
            if gate.left(token) != nil { gate.lockNow() }
            return Response(200, headers: [Self.setCookie("", for: 0)])
        case ("GET", "/api/sessions"):
            guard gate.left(token) != nil else { return Response(401) }
            let (list, choices, answering, limited, usage) = lock.withLock { looked = Date(); return (sessions, self.choices, self.answering, self.limited, self.usage) }
            return .json(list.map { Self.row($0, choice: answering ? choices[$0.id] ?? PhoneChoice() : PhoneChoice(why: Self.off), limited: limited, usage: usage) })
        case ("GET", "/api/usage"):
            guard gate.left(token) != nil else { return Response(401) }
            return .json(lock.withLock { usage })
        case ("GET", "/api/conversation"):
            guard gate.left(token) != nil else { return Response(401) }
            // Only a session on the list: the phone's words never become part of a file's path.
            guard let s = lock.withLock({ sessions.first { $0.id == r.query["id"] } }) else { return Response(404) }
            let turns = conversation(s, min(max(Int(r.query["limit"] ?? "") ?? 8, 1), 60))
            // Reading can take a moment: locked meanwhile means nothing goes out.
            guard gate.left(token) != nil else { return Response(401) }
            lock.withLock { for t in turns where !t.pictures.isEmpty { pictures[s.id + "/" + t.id] = t.pictures }; if pictures.count > 2000 { pictures = [:] } }
            let opens = lock.withLock { pages }?.isOn == true
            return .json(turns.map { t in
                var said = Said(id: t.id, you: t.who == .you, text: Redactor.redact(t.text), pictures: t.pictures.count, at: t.at?.timeIntervalSince1970)
                if t.who == .assistant {
                    // The ones its words name come first; then what it looked at, the newest first.
                    let named = Linker.pictures(in: t.text, cwd: s.cwd), all = named + t.looked.reversed().filter { !named.contains($0) }
                    let got = all.lazy.compactMap { self.look($0) }.prefix(Self.looksPerTurn)
                    if !got.isEmpty { said.looks = Array(got) }
                }
                if opens {
                    // A page linked in the words is opened there; the rest are named below them.
                    let more = t.pages.filter { if case .web(let u) = $0 { return !said.text.contains(u.absoluteString) } else { return true } }
                    said.pages = more.map(\.name)
                    lock.withLock { if openable.count > 500 { openable = [:] }; openable[s.id + "/" + t.id] = (more, said.text) }
                }
                return said
            })
        case ("POST", "/api/open"):
            struct Told: Codable { var url: String?, problem: String? }
            guard let token, gate.left(token) != nil else { return Response(401) }
            let o = ((try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]) ?? [:]
            guard let of = o["id"] as? String, let turn = o["turn"] as? String, let from = lock.withLock({ openable[of + "/" + turn] }) else { return .json(Told(problem: "That page isn't in this conversation any more.")) }
            let page: LocalPage?
            if let n = o["n"] as? Int { page = from.pages.indices.contains(n) ? from.pages[n] : nil }
            else if let u = o["url"] as? String, from.text.contains(u) { page = LocalPage.web(u) } else { page = nil }
            guard let page, let url = lock.withLock({ pages })?.address(for: page, unlock: token) else { return .json(Told(problem: "This page can't be opened on the phone.")) }
            onEvent?("opened page \(Redactor.redact(page.name))")
            return .json(Told(url: url))
        case ("GET", "/api/changes"):
            guard gate.left(token) != nil else { return Response(401) }
            guard let s = lock.withLock({ sessions.first { $0.id == r.query["id"] } }), s.cwd.hasPrefix("/") else { return Response(404) }
            struct Told: Codable { var git: Bool, count = 0, added = 0, removed = 0, more = 0, files: [Changes.File]? = nil }
            let now = DispatchTime.now(), brief = r.query["brief"] == "1"
            let kept = lock.withLock { changes[s.cwd] }
            var c = kept.flatMap { now < $0.1 + (brief ? 15 : 3) ? $0.0 : nil }
            if c == nil, kept.map({ now >= $0.1 + (brief ? 15 : 3) }) ?? true {
                c = Changes.read(in: s.cwd)
                lock.withLock { if changes.count > 50 { changes = [:] }; changes[s.cwd] = (c, .now()) }
            }
            guard gate.left(token) != nil else { return Response(401) }
            guard var c else { return .json(Told(git: false)) }
            if !brief { for i in c.files.indices { c.files[i].look = c.files[i].picture.flatMap(look) } }
            return .json(Told(git: true, count: c.files.count + c.more, added: c.added, removed: c.removed, more: c.more, files: brief ? nil : c.files))
        case ("GET", "/api/picture") where r.query["k"] != nil:
            guard gate.left(token) != nil else { return Response(401) }
            guard let p = lock.withLock({ looks[r.query["k"]!] }), let jpeg = PhoneFiles.small(p, side: r.query["big"] == "1" ? 2600 : 520) else { return Response(404) }
            return gate.left(token) == nil ? Response(401) : Response(200, "image/jpeg", jpeg)
        case ("GET", "/api/picture"):
            guard gate.left(token) != nil else { return Response(401) }
            guard let of = r.query["id"], let turn = r.query["turn"], let n = r.query["n"].flatMap({ Int($0) }),
                  let list = lock.withLock({ pictures[of + "/" + turn] }), list.indices.contains(n), let jpeg = PhoneFiles.small(list[n]) else { return Response(404) }
            return gate.left(token) == nil ? Response(401) : Response(200, "image/jpeg", jpeg)
        case ("POST", "/api/upload"):
            struct Told: Codable { var file: String?, problem: String? }
            guard gate.left(token) != nil else { return Response(401) }
            guard let files, lock.withLock({ answering }) else { return .json(Told(problem: Self.off)) }
            guard let id = files.save(r.body, named: r.query["name"] ?? "") else { return .json(Told(problem: "This kind of file can't be sent.")) }
            return .json(Told(file: id))
        case ("GET", "/api/push"):
            guard gate.left(token) != nil else { return Response(401) }
            guard let push, let key = push.publicKey else { return Response(404) }
            return .json(["key": key])
        case ("POST", "/api/push"), ("POST", "/api/push/off"):
            guard gate.left(token) != nil else { return Response(401) }
            guard let push, let at = ((try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any])?["endpoint"] as? String else { return Response(400) }
            if r.path == "/api/push/off" { push.remove(at); onEvent?("notifications_off"); return Response(200) }
            let known = push.has(at)
            guard push.add(at) else { return Response(400) }
            if !known { onEvent?("notifications_on") }
            return Response(200)
        case ("POST", "/api/reply"), ("POST", "/api/option"), ("POST", "/api/decide"), ("POST", "/api/answers"), ("POST", "/api/feedback"), ("POST", "/api/stop"):
            guard gate.left(token) != nil else { return Response(401) }
            return carryOut(r)
        default: return Response(404)
        }
    }

    /// The name the phone gets for a picture, with its shape; nil when there is none to show. By its place and when it was
    /// written, so one drawn anew is fetched anew.
    private func look(_ path: String) -> Look? {
        guard Linker.pictureTypes.contains((path as NSString).pathExtension.lowercased()),
              let a = try? FileManager.default.attributesOfItem(atPath: path), a[.type] as? FileAttributeType == .typeRegular else { return nil }
        let pasted = path.hasPrefix(PastedPictures.folder), at = pasted ? 0 : (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let k = SHA256.hash(data: Data("\(path)|\(at)|\(a[.size] ?? 0)".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        if let l = lock.withLock({ shapes[k] }) { return l }
        guard let size = PhoneFiles.shape(path) else { return nil }
        let l = Look(k: k, w: size.0, h: size.1)
        lock.withLock { if looks.count > 3000 { looks = [:]; shapes = [:] }; looks[k] = path; shapes[k] = l }
        return l
    }

    public static let off = "To answer from here, right-click the ClockOffice icon on your Mac, open “Phone page” and switch on “Answer from the phone”."

    private func carryOut(_ r: Request) -> Response {
        struct Told: Codable { var ok: Bool, problem: String? }
        let (choices, answering) = lock.withLock { (self.choices, self.answering) }
        guard answering, let act else { return .json(Told(ok: false, problem: Self.off)) }
        guard let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any], let id = o["id"] as? String else { return Response(400) }
        let what: PhoneAct
        switch r.path {
        case "/api/reply":
            guard let mark = o["mark"] as? String, let asking = o["asking"] as? Bool, let text = o["text"] as? String else { return Response(400) }
            let ids = o["files"] as? [String] ?? []
            guard ids.count <= PhoneFiles.perMessage, let paths = ids.isEmpty ? [] : files?.paths(ids) else {
                return .json(Told(ok: false, problem: "Not sent: a file didn't make it to your Mac. Take it off and add it again."))
            }
            what = .reply(session: id, mark: mark, asking: asking, text: text, files: paths)
        case "/api/option":
            guard let mark = o["mark"] as? String, let n = o["n"] as? Int, n >= 0 else { return Response(400) }
            what = .option(session: id, mark: mark, n: n)
        case "/api/answers":
            guard let ask = o["ask"] as? String, let picks = o["picks"] as? [[Int]], let words = o["words"] as? [String] else { return Response(400) }
            what = .answers(session: id, ask: ask, picks: picks, words: words)
        case "/api/stop": what = .stop(session: id)
        case "/api/feedback":
            guard let ask = o["ask"] as? String, let text = o["text"] as? String else { return Response(400) }
            what = .feedback(session: id, ask: ask, text: text)
        default:
            guard let ask = o["ask"] as? String, let allow = o["allow"] as? Bool else { return Response(400) }
            // Whatever the page showed: what was not there to read in full cannot be allowed from the phone.
            if allow, choices[id]?.ask?.id != ask || choices[id]?.ask?.whole != true {
                return .json(Told(ok: false, problem: "Not allowed: this request has changed, or can't be shown here in full."))
            }
            what = .decide(session: id, ask: ask, allow: allow)
        }
        final class Box: @unchecked Sendable { let lock = NSLock(); var said: String?? = nil }
        let box = Box(), done = DispatchSemaphore(value: 0)
        act(what) { problem in box.lock.withLock { box.said = .some(problem) }; done.signal() }
        guard done.wait(timeout: .now() + 15) == .success, let said = box.lock.withLock({ box.said }) else {
            return .json(Told(ok: false, problem: "Your Mac is slow to answer. Look whether it arrived before you send it again."))
        }
        return .json(Told(ok: said == nil, problem: said))
    }

    private func unlock(_ code: String) -> Response {
        struct Told: Codable { var left: Int?, blocked: Bool }
        switch gate.unlock(code) {
        case .open(let token):
            onEvent?("unlocked")
            return .json(State(unlocked: true, left: PhoneGate.unlockSeconds, blocked: false, digits: gate.length ?? 0), headers: [Self.setCookie(token, for: Int(PhoneGate.unlockSeconds))])
        case .wrong(let left): onEvent?("wrong_passcode"); return .json(Told(left: left, blocked: false), status: 401)
        case .blocked: onEvent?("blocked"); return .json(Told(left: 0, blocked: true), status: 401)
        case .notSet, .failed: return Response(503)
        }
    }

    private static func setCookie(_ value: String, for seconds: Int) -> (String, String) {
        ("Set-Cookie", "\(cookie)=\(value); Path=/; Max-Age=\(seconds); Secure; HttpOnly; SameSite=Strict")
    }
    static func cookie(_ header: String?) -> String? {
        let mine = (header ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix(cookie + "=") }
        return mine.count == 1 ? String(mine[0].dropFirst(cookie.count + 1)) : nil
    }

    static func row(_ s: Session, choice: PhoneChoice, limited: Bool, usage: Usage = Usage()) -> Row {
        let line = (s.state == .asking ? s.headline ?? s.question : s.inShort) ?? s.title
        return Row(id: s.id, project: Redactor.redact(s.project), title: Redactor.redact(s.title), tool: s.tool, state: s.state.rawValue,
                   since: s.since.timeIntervalSince1970, line: Redactor.redact(line),
                   // Only a dialog's words: a question Claude ended on is in the conversation already.
                   question: s.state == .asking && s.certain ? s.question.map(Redactor.redact) : nil,
                   limited: limited && s.tool == "Claude Code" && s.state == .working,
                   mark: Snapshot.mark(s.stamp), options: choice.ask == nil && choice.why == nil ? s.options.map { Redactor.redact($0.label) } : [],
                   canType: choice.canType, why: choice.why, ask: choice.ask, link: choice.link, model: usage.models[s.id], context: usage.contexts[s.id], canStop: choice.canStop ? true : nil)
    }

    // MARK: The wire

    /// The head has room for cookies a page shown through `PhonePages` set on this host name: they come along here too.
    static let headLimit = 65_536, bodyLimit = 16_384, openLimit = 24

    /// Reads one request. Nil while it is incomplete; throws when it is not one this door takes.
    struct Refused: Error { var status: Int }
    /// `room`: how much a request may carry, by its method, path and headers.
    static func parse(_ d: Data, admit: ([String: String]) -> Bool = { _ in true }, room: (String, String, [String: String]) -> Int = { _, _, _ in bodyLimit }) throws -> Request? {
        guard let end = d.range(of: Data("\r\n\r\n".utf8)) else {
            if d.count > headLimit { throw Refused(status: 431) }
            return nil
        }
        guard end.lowerBound - d.startIndex <= headLimit else { throw Refused(status: 431) }
        guard let head = String(data: d[d.startIndex..<end.lowerBound], encoding: .utf8) else { throw Refused(status: 400) }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/"),
              ["GET", "POST"].contains(first[0]) else { throw Refused(status: 400) }
        var headers: [String: String] = [:]
        for l in lines {
            guard let colon = l.firstIndex(of: ":"), colon != l.startIndex else { throw Refused(status: 400) }
            let name = l[..<colon].lowercased()
            guard !name.contains(where: \.isWhitespace) else { throw Refused(status: 400) }
            guard headers[name] == nil || !["host", "content-length", "cookie", "origin", "x-clockoffice"].contains(name) else { throw Refused(status: 400) }
            headers[name] = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard admit(headers) else { throw Refused(status: 403) }
        guard headers["transfer-encoding"] == nil else { throw Refused(status: 400) }
        var length = 0
        if let said = headers["content-length"] {
            guard !said.isEmpty, said.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(said) else { throw Refused(status: 400) }
            guard n <= room(String(first[0]), String(first[1]), headers) else { throw Refused(status: 413) }
            length = n
        }
        let rest = d[end.upperBound...]
        guard rest.count >= length else { return nil }
        guard let parts = URLComponents(string: "http://phone" + first[1]) else { throw Refused(status: 400) }
        var query: [String: String] = [:]
        for q in parts.queryItems ?? [] where query[q.name] == nil { query[q.name] = q.value ?? "" }
        return Request(method: String(first[0]), path: parts.path, query: query, headers: headers, body: Data(rest.prefix(length)))
    }

    static func wire(_ r: Response) -> Data {
        let words = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 413: "Content Too Large",
                     431: "Request Header Fields Too Large", 503: "Service Unavailable"]
        let fixed: [(String, String)] = [
            ("Content-Type", r.type), ("Content-Length", String(r.body.count)), ("Connection", "close"),
            ("Cache-Control", "no-store"), ("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "no-referrer"),
            ("Cross-Origin-Resource-Policy", "same-origin"), ("Cross-Origin-Opener-Policy", "same-origin"), ("X-Frame-Options", "DENY"),
            ("Content-Security-Policy", "default-src 'none'; script-src 'self' \(PhonePage.hashes.js); style-src 'self' \(PhonePage.hashes.css); img-src 'self'; connect-src 'self'; manifest-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"),
        ]
        let head = "HTTP/1.1 \(r.status) \(words[r.status] ?? "Error")\r\n" + (fixed + r.headers).map { "\($0.0): \($0.1)\r\n" }.joined() + "\r\n"
        return Data(head.utf8) + r.body
    }

    /// Opens the door for this Mac's name and login. Returns the port once it listens.
    /// `identity`: the page's certificate. Only tests go without one, and without the line.
    /// `pages`: whether pages of this Mac are shown on the phone, each at a port of its own. When they can't be, the rest
    /// works without.
    @discardableResult
    public func start(me: Tailnet.Me, port: UInt16, identity: SecIdentity?, pages: Bool = false) throws -> UInt16 {
        let at = try open(me: me, port: port, identity: identity)
        if pages {
            let p = PhonePages(gate: gate) { [weak self] in self.map { d in d.lock.withLock { d.answering } } ?? false }
            if (try? p.start(me: me, identity: identity, admit: { [weak self] in self?.isMine($0) ?? false })) != nil { lock.withLock { self.pages = p } }
        }
        return at
    }

    private func open(me: Tailnet.Me, port: UInt16, identity: SecIdentity?) throws -> UInt16 {
        stop()
        let params: NWParameters
        if let identity, let sec = sec_identity_create(identity) {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            params = NWParameters(tls: tls)
        } else if identity == nil, me.address == "127.0.0.1" {
            params = .tcp
        } else { throw Tailnet.Problem("The phone page's certificate can't be used.") }
        lock.withLock { secure = identity != nil }
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) ?? c.cancel() }
        let ready = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var ok = false }
        let box = Box()
        l.stateUpdateHandler = { [weak self, weak l] state in
            switch state {
            case .ready: box.ok = true; ready.signal()
            case .failed, .waiting:
                ready.signal()
                // Open a moment ago and not any more (the network went away): the app is told, and opens it again.
                guard let self, let l, self.lock.withLock({ self.listener === l }) else { return }
                self.stop(); self.onLost?()
            case .cancelled: ready.signal()
            default: break
            }
        }
        l.start(queue: .global(qos: .userInitiated))
        guard ready.wait(timeout: .now() + 5) == .success, box.ok, let real = l.port?.rawValue else {
            l.cancel()
            throw Tailnet.Problem("The phone page could not open its connection on this Mac: another program may be using it.")
        }
        lock.withLock { listener = l; self.me = me; self.port = real; known = [:]; expected = [:] }
        guard identity != nil else { return real }
        do {
            let line = try PhoneLine(address: me.address, port: port, door: real, admit: { [weak self] in self?.isMine($0) ?? false },
                                     expect: { [weak self] p, from in self?.lock.withLock { self?.expected[p] = from } })
            lock.withLock { self.line = line; self.port = line.port }
            return line.port
        } catch { stop(); throw error }
    }

    /// Closes the door and ends any unlock.
    public func stop() {
        gate.lockNow()
        let (l, w, p) = lock.withLock { () -> (NWListener?, PhoneLine?, PhonePages?) in me = nil; openable = [:]; looks = [:]; shapes = [:]; changes = [:]; defer { listener = nil; line = nil; pages = nil }; return (listener, line, pages) }
        p?.stop(); w?.close(); l?.cancel()
    }

    /// Whether a caller's device is the user's own.
    public func isMine(_ address: String) -> Bool {
        guard let me = lock.withLock({ me }) else { return false }
        let now = DispatchTime.now()
        if let k = lock.withLock({ known[address] }), now < k.at + 60 { return k.mine }
        let login = who(address), mine = login == me.login
        // Tailscale did not answer, as when the Mac wakes: asked again in a moment, not after a minute.
        lock.withLock { if known.count > 200 { known = [:] }; known[address] = (mine, login == nil ? now - 58 : now) }
        return mine
    }

    /// A file is waited for only from a phone that is unlocked and may answer; anything else stays small.
    private func room(_ method: String, _ target: String, _ headers: [String: String]) -> Int {
        guard method == "POST", target.hasPrefix("/api/upload?"), headers["x-clockoffice"] == "phone", files != nil, lock.withLock({ answering }),
              gate.left(Self.cookie(headers["cookie"])) != nil else { return Self.bodyLimit }
        return PhoneFiles.limit
    }

    private func accept(_ c: NWConnection) {
        // Before a single byte is read from it.
        let secure = lock.withLock { self.secure }
        guard case .hostPort(_, let from) = c.endpoint,
              let caller = lock.withLock({ secure ? expected.removeValue(forKey: from.rawValue) : "127.0.0.1" }), secure || isMine(caller) else { c.cancel(); return }
        guard lock.withLock({ () -> Bool in guard open < Self.openLimit else { return false }; open += 1; return true }) else { c.cancel(); return }
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed: c.cancel()
            case .cancelled: c.stateUpdateHandler = nil; self?.lock.withLock { self?.open -= 1 }
            default: break
            }
        }
        c.start(queue: .global(qos: .userInitiated))
        // A request has ten seconds to arrive (a phone that just woke needs them), a file a minute, and the whole exchange a minute and a half.
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { c.cancel() }
        read(c, Data(), from: caller, until: .now() + 10)
    }

    private func read(_ c: NWConnection, _ soFar: Data, from caller: String, until: DispatchTime) {
        let late = DispatchWorkItem { c.cancel() }
        DispatchQueue.global().asyncAfter(deadline: until, execute: late)
        c.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, done, error in
            late.cancel()
            guard let self, error == nil else { c.cancel(); return }
            let buf = soFar + (data ?? Data())
            do {
                if let r = try Self.parse(buf, admit: { self.admitted($0) != nil }, room: self.room) { self.send(c, self.answer(r)); if r.path == "/" { self.onVisit?(caller) } }
                else if done { c.cancel() }
                // More than a small request ever is: a file that was let in.
                else { self.read(c, buf, from: caller, until: soFar.count <= Self.headLimit + Self.bodyLimit && buf.count > Self.headLimit + Self.bodyLimit ? .now() + 60 : until) }
            } catch {
                let status = (error as? Refused)?.status ?? 400
                // Too many cookies, set by a page shown on the phone: the browser drops them all, ClockOffice's too, and
                // the phone asks for the passcode again instead of failing until its website data is cleared.
                self.send(c, Response(status, headers: status == 431 ? [("Clear-Site-Data", "\"cookies\"")] : []))
            }
        }
    }

    private func send(_ c: NWConnection, _ r: Response) {
        c.send(content: Self.wire(r), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}

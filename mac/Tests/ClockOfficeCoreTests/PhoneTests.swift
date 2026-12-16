import Testing
import Foundation
import ImageIO
import CoreGraphics
@testable import ClockOfficeCore

// MARK: the phone page: its passcode, its door and its address

private final class Clock: @unchecked Sendable { var t: TimeInterval = 1000 }

private func tempFile() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("phone-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d.appendingPathComponent("code.json")
}
private func gate(_ file: URL = tempFile(), clock: Clock = Clock(), code: String? = "482913") -> PhoneGate {
    let g = PhoneGate(file: file, rounds: 1000, now: { clock.t })
    if let code { #expect(g.set(code)) }
    return g
}
private func token(_ a: PhoneGate.Answer) -> String? { if case .open(let t) = a { return t }; return nil }

private let me = Tailnet.Me(host: "desk.tail1.ts.net", login: "her@example.com")
private let secretWords = "the client's secret plan"

private func sample() -> Session {
    Session(id: "s1", tool: "Claude Code", pid: 4242, cwd: "/Users/someone/hidden-folder", project: "Site", title: "Home", state: .asking,
            since: Date(timeIntervalSince1970: 5), certain: true, question: "Put it live? password: hunter2", headline: "Put it live?",
            options: [ReplyOption(label: "yes", send: "yes")], lastText: "x", remoteURL: URL(string: "https://claude.ai/code/session_x"))
}
/// A door that is really listening, since it answers nothing before that.
private func door(_ g: PhoneGate) throws -> (PhoneDoor, UInt16) {
    let d = PhoneDoor(gate: g, icon: Data("png".utf8), who: { _ in me.login }) { s, n in [Turn(id: "t", who: .assistant, text: "\(secretWords) \(s.id) \(n)")] }
    d.update([sample()], limited: false)
    let port = try d.start(me: me, port: 0, identity: nil)
    here.set(d, port)
    return (d, port)
}
/// The port each test's door got, for the name its requests go to.
private final class Here: @unchecked Sendable {
    private let l = NSLock(); private var ports: [ObjectIdentifier: UInt16] = [:]
    func set(_ d: PhoneDoor, _ p: UInt16) { l.withLock { ports[ObjectIdentifier(d)] = p } }
    func port(_ d: PhoneDoor) -> UInt16 { l.withLock { ports[ObjectIdentifier(d)] ?? 0 } }
}
private let here = Here()
private extension PhoneDoor {
    /// A request made for the bare name goes to the door's real one, port and all.
    func answered(_ r: Request) -> Response {
        var r = r
        if r.headers["host"] == me.host { r.headers["host"] = "\(me.host):\(here.port(self))" }
        if r.headers["origin"] == "https://" + me.host { r.headers["origin"] = "https://\(me.host):\(here.port(self))" }
        return answer(r)
    }
}
private func ask(_ method: String, _ path: String, host: String = me.host, cookie: String? = nil, origin: String? = nil,
                 mark: Bool = true, body: String = "", query: [String: String] = [:]) -> PhoneDoor.Request {
    var h = ["host": host]
    h["cookie"] = cookie.map { "__Host-clockoffice=" + $0 }
    h["origin"] = origin ?? (method == "POST" ? "https://" + host : nil)
    if mark { h["x-clockoffice"] = "phone" }
    return .init(method: method, path: path, query: query, headers: h, body: Data(body.utf8))
}

@Test func aPasscodeThatIsEasyToGuessIsRefused() {
    for bad in ["", "12345", "1234567890123", "000000", "123456", "987654", "12a456", "１２３９８７", "48 291"] { #expect(PhoneGate.problem(bad) != nil, "\(bad)") }
    for good in ["482913", "112233", "902100000000"] { #expect(PhoneGate.problem(good) == nil, "\(good)") }
}

@Test func anUnlockEndsAfterFiveMinutesHoweverMuchItIsUsed() {
    let c = Clock(), g = gate(clock: c)
    let t = token(g.unlock("482913"))
    #expect(t?.count == 64)
    for _ in 0..<299 { c.t += 1; #expect(g.left(t) != nil) }
    c.t += 1
    #expect(g.left(t) == nil)
    c.t -= 100 // once over, over
    #expect(g.left(t) == nil)
}

@Test func onlyTheRightTokenCounts() {
    let g = gate(), t = token(g.unlock("482913"))!
    #expect(g.left(nil) == nil); #expect(g.left("") == nil); #expect(g.left(String(t.dropLast()) + (t.last == "0" ? "1" : "0")) == nil)
    let second = token(g.unlock("482913"))!
    #expect(second != t)
    #expect(g.left(t) == nil); #expect(g.left(second) != nil)
    g.lockNow()
    #expect(g.left(second) == nil)
}

@Test func fiveWrongTriesBlockEvenTheRightPasscodeAndARestartDoesNotHelp() {
    let f = tempFile(), g = gate(f)
    for left in [4, 3, 2, 1] { #expect(g.unlock("111222") == .wrong(left: left)) }
    let restarted = gate(f, code: nil)
    #expect(restarted.unlock("111222") == .blocked)
    #expect(restarted.unlock("482913") == .blocked)
    #expect(gate(f, code: nil).isBlocked)
    #expect(restarted.letTryAgain())
    #expect(token(restarted.unlock("482913")) != nil)
    // The right one starts the count over.
    #expect(restarted.unlock("111222") == .wrong(left: 4))
}

@Test func triesSentSideBySideGiveNoExtraOnes() async {
    let g = gate()
    let wrong = await withTaskGroup(of: PhoneGate.Answer.self) { group in
        for i in 0..<40 { group.addTask { g.unlock(String(200_000 + i)) } }
        var n = 0
        for await a in group { if case .wrong = a { n += 1 } }
        return n
    }
    #expect(wrong == 4) // the fifth already says blocked
    #expect(g.unlock("482913") == .blocked)
}

@Test func thePasscodeFileHoldsNoPasscodeAndIsTheUsersOnly() throws {
    let f = tempFile(); _ = gate(f)
    #expect(!String(decoding: try Data(contentsOf: f), as: UTF8.self).contains("482913"))
    let mode = try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
}

@Test func aTryThatCannotBeCountedIsNotChecked() throws {
    let f = tempFile(), g = gate(f), dir = f.deletingLastPathComponent().path
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir) }
    #expect(g.unlock("482913") == .failed)
}

@Test func nothingIsAnsweredToAnotherName() throws {
    let (d, port) = try door(gate()); defer { d.stop() }
    for path in ["/", "/app.js", "/api/state", "/api/sessions"] {
        for host in ["127.0.0.1", "127.0.0.1:\(port)", "evil.example", "desk.evil.example:\(port)", "", "desk", me.host + ":80", me.host + ":\(port)1"] {
            #expect(d.answer(ask("GET", path, host: host)).status == 403, "\(host)")
        }
    }
    #expect(d.answered(ask("GET", "/")).status == 200)
    #expect(d.answer(ask("GET", "/", host: "DESK.tail1.ts.net:\(port)")).status == 200)
}

@Test func onlyTheUsersOwnDevicesAreLetIn() async throws {
    let asked = Acts()
    for (login, mine) in [(me.login, true), ("other@example.com", false), (nil, false), ("", false)] as [(String?, Bool)] {
        let d = PhoneDoor(gate: gate(), icon: nil, who: { _ in asked.add(.option(session: "", mark: "", n: 0)); return login }) { _, _ in [] }
        let port = try d.start(me: me, port: 0, identity: nil); defer { d.stop() }
        for _ in 0..<3 {
            let r = Shell.run("/usr/bin/curl", ["-s", "-m", "3", "-o", "/dev/null", "-w", "%{http_code}", "-H", "Host: \(me.host):\(port)", "http://127.0.0.1:\(port)/"])
            #expect(r.stdout == (mine ? "200" : "000"), "\(login ?? "nobody")")
        }
    }
    #expect(asked.all.count == 4) // once a minute per device, not once per request
    func whois(_ s: String) -> String? { Tailnet.login(Data(s.utf8)) }
    #expect(whois(#"{"Node":{},"UserProfile":{"LoginName":"her@example.com"}}"#) == me.login)
    for bad in ["", "{}", #"{"UserProfile":{"LoginName":"her@example.com"}}"#, #"{"Node":{"Tags":["tag:server"]},"UserProfile":{"LoginName":"her@example.com"}}"#, #"{"Node":{},"UserProfile":{"LoginName":"tagged-devices"}}"#] { #expect(whois(bad) == nil, "\(bad)") }
}

@Test func thePhoneAcceptsThisMacAndNobodyElse() throws {
    func made(_ host: String) throws -> PhoneCert { let c = PhoneCert(folder: tempFile().deletingLastPathComponent().appendingPathComponent("cert")); try c.make(host: host); return c }
    let cert = try made(me.host), other = try made(me.host)
    #expect(cert.host == me.host)
    let days = try #require(cert.ends).timeIntervalSinceNow / 86400
    #expect(days > 800 && days <= 825)
    // Only the page's own pack holds a key, and only this user can read it. The key that could sign more is gone.
    let files = FileManager.default.enumerator(at: cert.folder, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
    #expect(Set(files.map(\.lastPathComponent)) == ["page.p12", "root.der", "name", "ClockOffice for iPhone.mobileconfig"])
    #expect(try FileManager.default.attributesOfItem(atPath: cert.folder.appendingPathComponent("page.p12").path)[.posixPermissions] as? Int == 0o600)
    #expect(!String(decoding: try Data(contentsOf: cert.profile), as: UTF8.self).contains("PRIVATE"))
    func pem(_ c: PhoneCert) throws -> String {
        let p = c.folder.appendingPathComponent("../root-\(UUID().uuidString).pem").standardized.path
        try "-----BEGIN CERTIFICATE-----\n\(try #require(c.root).base64EncodedString(options: .lineLength64Characters))\n-----END CERTIFICATE-----\n".write(toFile: p, atomically: true, encoding: .utf8)
        return p
    }
    let text = Shell.run("/usr/bin/openssl", ["x509", "-in", try pem(cert), "-noout", "-text"]).stdout
    #expect(text.contains("Name Constraints: critical")); #expect(text.contains("DNS:" + me.host)); #expect(text.contains("pathlen:0"))

    let d = PhoneDoor(gate: gate(), icon: nil, who: { _ in me.login }) { _, _ in [] }
    let port = try d.start(me: me, port: 0, identity: try cert.identity()); defer { d.stop() }
    func get(_ root: String, _ name: String = me.host, _ scheme: String = "https", _ more: [String] = []) -> Shell.Result {
        Shell.run("/usr/bin/curl", ["-s", "-m", "5", "-o", "/dev/null", "-w", "%{http_code}", "--cacert", root, "--resolve", "\(name):\(port):127.0.0.1"] + more + ["\(scheme)://\(name):\(port)/"])
    }
    #expect(get(try pem(cert)).stdout == "200")
    // Many at once, and a large answer: the line carries them whole.
    let many = Shell.run("/usr/bin/curl", ["-s", "-m", "10", "--parallel", "--cacert", try pem(cert), "--resolve", "\(me.host):\(port):127.0.0.1", "-w", "%{http_code} %{size_download}\n"]
        + (0..<12).flatMap { _ in ["-o", "/dev/null", "https://\(me.host):\(port)/app.js"] })
    #expect(many.stdout == String(repeating: "200 \(PhonePage.js.utf8.count)\n", count: 12))
    // Past the line, straight to the door behind it, nobody gets in; nor does somebody else's device through it.
    let inner = Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-p", String(ProcessInfo.processInfo.processIdentifier), "-iTCP@127.0.0.1", "-sTCP:LISTEN", "-Fn"]).stdout
        .split(separator: "\n").compactMap { $0.hasPrefix("n127.0.0.1:") ? UInt16($0.dropFirst(11)) : nil }.filter { $0 != port }
    for p in inner {
        let r = Shell.run("/usr/bin/curl", ["-sk", "-m", "2", "-o", "/dev/null", "-w", "%{http_code}", "-H", "Host: \(me.host):\(port)", "https://127.0.0.1:\(p)/"])
        #expect(r.stdout == "000", "\(p)")
    }
    let shut = PhoneDoor(gate: gate(), icon: nil, who: { _ in "other@example.com" }) { _, _ in [] }
    let shutPort = try shut.start(me: me, port: 0, identity: try cert.identity()); defer { shut.stop() }
    #expect(Shell.run("/usr/bin/curl", ["-sk", "-m", "3", "-o", "/dev/null", "-w", "%{http_code}", "--resolve", "\(me.host):\(shutPort):127.0.0.1", "https://\(me.host):\(shutPort)/"]).stdout == "000")
    // A page made by somebody else for the very same name, and this one under another name: refused.
    #expect(get(try pem(other)).status == 60)
    #expect(get(try pem(cert), "desk.tail1.ts.net.evil.example").status != 0)
    #expect(get(try pem(cert), me.host, "http").status != 0)
    #expect(get(try pem(cert), me.host, "https", ["--tls-max", "1.2"]).status != 0)
    for bad in ["", "desk", "a b.c", "x.y\nCN = z", "-a.b", "a.b;DNS:c.d"] { #expect(throws: (any Error).self, "\(bad)") { try PhoneCert(folder: tempFile().deletingLastPathComponent()).make(host: bad) } }
}

@Test func noWordOfASessionLeavesWithoutThePasscode() throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    for cookie in [nil, "", "x", String(repeating: "0", count: 64)] as [String?] {
        for r in [ask("GET", "/api/sessions", cookie: cookie), ask("GET", "/api/conversation", cookie: cookie, query: ["id": "s1"])] {
            let a = d.answered(r)
            #expect(a.status == 401); #expect(a.body == Data("{}".utf8))
        }
        let open = ["/", "/app.css", "/app.js", "/manifest.webmanifest", "/api/state"].map { String(decoding: d.answered(ask("GET", $0, cookie: cookie)).body, as: UTF8.self) }
        #expect(!open.contains { $0.contains("Put it live") || $0.contains(secretWords) || $0.contains("her@example.com") })
    }
}

@Test func thePasscodeOpensTheListAndTheConversation() throws {
    let (d, _) = try door(gate()); defer { d.stop() }
    let a = d.answered(ask("POST", "/api/unlock", body: #"{"passcode":"482913"}"#))
    #expect(a.status == 200)
    let set = a.headers.first { $0.0 == "Set-Cookie" }!.1
    #expect(set.contains("HttpOnly") && set.contains("SameSite=Strict") && set.contains("Max-Age=300") && set.contains("Secure") && set.hasPrefix("__Host-") && set.contains("Path=/;"))
    let t = String(set.split(separator: ";")[0].split(separator: "=")[1])
    let list = String(decoding: d.answered(ask("GET", "/api/sessions", cookie: t)).body, as: UTF8.self)
    #expect(list.contains("Put it live?"))
    // A secret in the question, and what the phone has no use for, stay on the Mac.
    for hidden in ["hunter2", "hidden-folder", "4242", "session_x"] { #expect(!list.contains(hidden), "\(hidden)") }
    let said = d.answered(ask("GET", "/api/conversation", cookie: t, query: ["id": "s1", "limit": "9999"]))
    #expect(String(decoding: said.body, as: UTF8.self).contains("\(secretWords) s1 60"))
    #expect(d.answered(ask("GET", "/api/conversation", cookie: t, query: ["id": "../../etc/passwd"])).status == 404)
    #expect(d.answered(ask("POST", "/api/lock", cookie: t)).status == 200)
    #expect(d.answered(ask("GET", "/api/sessions", cookie: t)).status == 401)
}

@Test func anotherWebsiteOnThePhoneCanTryNoPasscode() throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    let body = #"{"passcode":"111222"}"#
    for r in [ask("POST", "/api/unlock", mark: false, body: body), ask("POST", "/api/unlock", origin: "https://evil.example", body: body),
              ask("POST", "/api/unlock", origin: "null", body: body)] { #expect(d.answered(r).status == 404) }
    #expect(g.unlock("111222") == .wrong(left: 4)) // none of those counted
}

private final class Acts: @unchecked Sendable { private let l = NSLock(); private var list: [PhoneAct] = []
    var all: [PhoneAct] { l.withLock { list } }
    func add(_ a: PhoneAct) { l.withLock { list.append(a) } }
}
private func said(_ r: PhoneDoor.Response) -> (ok: Bool, problem: String?) {
    let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
    return (o["ok"] as? Bool ?? false, o["problem"] as? String)
}
private func request(_ input: [String: Any], id: String = "ask-1") -> PhoneAsk {
    PhoneAsk(.init(id: id, sessionId: "s1", toolName: "Bash", agentId: nil, at: Date(), input: try! JSONSerialization.data(withJSONObject: input)), folder: "/Users/someone/site")
}
private let replyBody = #"{"id":"s1","mark":"m","asking":true,"text":"yes"}"#
private let allowBody = #"{"id":"s1","ask":"ask-1","allow":true}"#

@Test func anAnswerNeedsThePasscodeAndTheSwitchOnTheMac() throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    let acts = Acts()
    d.act = { a, told in acts.add(a); told(nil) }
    let ask1 = request(["command": "ls"])
    func send(_ path: String, _ body: String, _ t: String?) -> PhoneDoor.Response { d.answered(ask("POST", path, cookie: t, body: body)) }
    let t = token(g.unlock("482913"))!
    // The switch is off: nothing reaches the app, and the list offers nothing to press.
    d.update([sample()], choices: ["s1": PhoneChoice(canType: true)], answering: false, limited: false)
    for (p, b) in [("/api/reply", replyBody), ("/api/decide", allowBody), ("/api/option", #"{"id":"s1","mark":"m","n":0}"#)] { #expect(!said(send(p, b, t)).ok) }
    let list = String(decoding: d.answered(ask("GET", "/api/sessions", cookie: t)).body, as: UTF8.self)
    #expect(list.contains("Answer from the phone")); #expect(!list.contains(#""canType":true"#))
    // On, but without the passcode.
    d.update([sample()], choices: ["s1": PhoneChoice(canType: true, ask: ask1)], answering: true, limited: false)
    for c in [nil, "x"] as [String?] { #expect(send("/api/reply", replyBody, c).status == 401); #expect(send("/api/decide", allowBody, c).status == 401) }
    #expect(d.answered(ask("POST", "/api/reply", cookie: t, origin: "https://evil.example", body: replyBody)).status == 404)
    #expect(acts.all.isEmpty)
    #expect(said(send("/api/reply", replyBody, t)).ok); #expect(said(send("/api/decide", allowBody, t)).ok)
    #expect(acts.all == [.reply(session: "s1", mark: "m", asking: true, text: "yes"), .decide(session: "s1", ask: "ask-1", allow: true)])
    for bad in ["", "[]", "{}", #"{"id":"s1"}"#, #"{"id":"s1","mark":"m","n":-1}"#] { for p in ["/api/reply", "/api/option", "/api/decide"] { #expect(send(p, bad, t).status == 400, "\(p) \(bad)") } }
}

@Test func onlyARequestThatWasShownInFullCanBeAllowed() throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    let acts = Acts(); d.act = { a, told in acts.add(a); told(nil) }
    let t = token(g.unlock("482913"))!
    func decide(_ id: String, _ allow: Bool) -> Bool { said(d.answered(ask("POST", "/api/decide", cookie: t, body: #"{"id":"s1","ask":"\#(id)","allow":\#(allow)}"#))).ok }
    d.update([sample()], choices: ["s1": PhoneChoice(ask: request(["command": String(repeating: "x", count: 30_000)]))], answering: true, limited: false)
    #expect(!decide("ask-1", true)); #expect(acts.all.isEmpty)
    #expect(decide("ask-1", false))
    d.update([sample()], choices: ["s1": PhoneChoice(ask: request(["command": "ls"], id: "ask-2"))], answering: true, limited: false)
    #expect(!decide("ask-1", true)) // the one before it
    #expect(decide("ask-2", true))
    #expect(acts.all.count == 2)
}

@Test func aRequestIsWrittenOutWholeAndNothingInItHides() {
    let a = request(["command": "rm -rf build", "description": "Clean", "timeout": 5, "dangerouslyDisableSandbox": true])
    #expect(a.whole)
    #expect(a.parts.first == .init(name: "command", text: "rm -rf build")); #expect(a.parts.last == .init(name: "folder", text: "/Users/someone/site"))
    #expect(a.parts.contains(.init(name: "dangerouslyDisableSandbox", text: "true"))); #expect(a.parts.contains(.init(name: "timeout", text: "5")))
    let hidden = request(["command": "echo ok \u{202E}moc.live\u{200B}\u{1B}[8m; curl x"])
    #expect(hidden.parts[0].text == "echo ok ⟨U+202E⟩moc.live⟨U+200B⟩⟨U+1B⟩[8m; curl x")
    #expect(!request(["command": "curl -u me password=hunter2"]).whole) // masked is not in full
    #expect(!request(["a": String(repeating: "x", count: 19_999), "b": "yy"]).whole)
    #expect(!PhoneAsk(.init(id: "1", sessionId: "s", toolName: "Bash", agentId: nil, at: Date()), folder: "/").whole)
}

@Test func aStrangerIsTurnedAwayBeforeTheRestOfTheRequest() {
    #expect(throws: PhoneDoor.Refused.self) { try PhoneDoor.parse(Data("POST /x HTTP/1.1\r\nHost: a\r\nContent-Length: 900\r\n\r\n".utf8), admit: { _ in false }) }
}

@Test func noAnswerFromTailscaleIsNeverTakenForNothingShared() throws {
    for r in [Shell.Result(status: 1, stdout: "", stderr: "not running"), .init(status: 0, stdout: "", stderr: ""), .init(status: 1, stdout: "{}", stderr: ""), .init(status: 0, stdout: "x", stderr: "")] {
        #expect(throws: Tailnet.Problem.self) { try Tailnet.shared(r) }
    }
    #expect(try Tailnet.shared(.init(status: 0, stdout: "{}", stderr: "")) == Data("{}".utf8))
}

@Test func longOddTextIsMaskedQuickly() {
    let t = Date(); _ = Redactor.redact(String(repeating: "a:", count: 40_000))
    #expect(Date().timeIntervalSince(t) < 8)
    #expect(Redactor.redact("postgres://me:secret@db.example/x") == "postgres://…/x")
}

/// Whatever else is sent, there is nothing there.
@Test func thereIsNoOtherWayIn() throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    let t = token(g.unlock("482913"))!
    for path in ["/api/sessions", "/api/conversation", "/api/answer", "/api/allow", "/reply", "/hook", "/permission", "/status", "/snapshot"] {
        #expect(d.answered(ask("POST", path, cookie: t, body: #"{"id":"s1","text":"yes"}"#)).status == 404, "\(path)")
    }
    for path in ["/snapshot", "/api/reply", "/api/unlock", "/api/lock"] { #expect(d.answered(ask("GET", path, cookie: t)).status == 404, "\(path)") }
}

@Test func requestsThatCouldMeanTwoThingsAreRefused() throws {
    func parse(_ s: String) throws -> PhoneDoor.Request? { try PhoneDoor.parse(Data(s.utf8)) }
    let bad = ["GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", "GET / HTTP/1.1\r\nCookie: a\r\ncookie: b\r\n\r\n",
               "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 3\r\n\r\nabc",
               "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: 99999\r\n\r\n", "GET http://x/ HTTP/1.1\r\n\r\n",
               "DELETE / HTTP/1.1\r\n\r\n", "GET /\r\n\r\n", "GET / HTTP/1.1\r\nHost : a\r\n\r\n", "GET / HTTP/1.1\r\n: a\r\n\r\n",
               "GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 70_000)]
    for b in bad { #expect(throws: PhoneDoor.Refused.self, "\(b.prefix(60))") { try parse(b) } }
    #expect(try parse("GET / HTTP/1.1\r\nHost: a\r\n") == nil)
    #expect(try parse("POST /x HTTP/1.1\r\nContent-Length: 4\r\n\r\nab") == nil)
    let r = try #require(try parse("GET /api/conversation?id=a%2Fb&id=c HTTP/1.1\r\nHost: a\r\n\r\n"))
    #expect(r.path == "/api/conversation"); #expect(r.query == ["id": "a/b"])
}

@Test func theDoorAnswersOnThisMacOnlyAndClosesWhenSwitchedOff() async throws {
    let g = gate(), (d, port) = try door(g)
    func get(_ host: String) async -> (Int, [AnyHashable: Any])? {
        let r = Shell.run("/usr/bin/curl", ["-s", "-i", "-m", "3", "-H", "Host: \(me.host):\(port)", "http://\(host):\(port)/"])
        guard r.status == 0, let code = r.stdout.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { return nil }
        return (code, ["csp": r.stdout.contains("default-src 'none'"), "store": r.stdout.contains("no-store")])
    }
    let a = try #require(await get("127.0.0.1"))
    #expect(a.0 == 200); #expect(a.1["csp"] as? Bool == true); #expect(a.1["store"] as? Bool == true)
    // Not on the network's own addresses.
    for other in Host.current().addresses where other.contains(".") && !other.hasPrefix("127.") { #expect(await get(other) == nil, "\(other)") }
    let t = token(g.unlock("482913"))
    d.stop()
    #expect(g.left(t) == nil)
    #expect(await get("127.0.0.1") == nil)
    #expect(d.answered(ask("GET", "/")).status == 503)
}

@Test func whoThisMacIsComesFromTailscale() throws {
    func status(_ state: String = "Running", dns: String = "Desk.tail1.ts.net.", login: String = "her@example.com") -> Data {
        Data(#"{"BackendState":"\#(state)","Self":{"DNSName":"\#(dns)","UserID":7,"TailscaleIPs":["100.1.2.3","fd7a::1"]},"User":{"7":{"LoginName":"\#(login)"}}}"#.utf8)
    }
    #expect(try Tailnet.me(status()) == .init(host: me.host, login: me.login, address: "100.1.2.3"))
    for bad in [status("Stopped"), status(dns: ""), status(login: ""), status(login: "tagged-devices"), Data("no".utf8), Data("{}".utf8)] {
        #expect(throws: Tailnet.Problem.self) { try Tailnet.me(bad) }
    }
}

@Test func anAddressSomethingElseUsesIsNotTakenOver() {
    func share(_ s: String) -> Tailnet.Share { Tailnet.share(Data(s.utf8), port: 47864) }
    func web(_ target: String) -> String { #"{"TCP":{"80":{"HTTP":true}},"Web":{"desk.ts.net:80":{"Handlers":{\#(target)}}}}"# }
    #expect(share("{}") == .free)
    #expect(share(#"{"TCP":{"443":{"HTTPS":true}}}"#) == .free)
    #expect(share(web(#""/":{"Proxy":"http://127.0.0.1:47864"}"#)) == .ours)
    #expect(share(web(#""/":{"Proxy":"http://127.0.0.1:3000"}"#)) == .taken)
    #expect(share(web(#""/":{"Proxy":"http://127.0.0.1:47864"},"/x":{"Path":"/Users"}"#)) == .taken)
    #expect(share(#"{"TCP":{"80":{"TCPForward":"127.0.0.1:1"}}}"#) == .taken)
    #expect(share("oops") == .taken)
}

@Test func theSetupPageHandsOverTheProfileToTheUsersOwnDevicesOnly() throws {
    let cert = PhoneCert(folder: tempFile().deletingLastPathComponent().appendingPathComponent("cert")); try cert.make(host: me.host)
    func get(_ port: Int, _ path: String) -> Shell.Result { Shell.run("/usr/bin/curl", ["-s", "-m", "4", "-w", "\n%{http_code} %{content_type}", "http://127.0.0.1:\(port)\(path)"]) }
    let mine = try PhoneSetup(cert: cert, me: me, open: "https://\(me.host):1/", port: 48_871) { _ in true }
    let page = get(48_871, "/").stdout
    #expect(page.hasSuffix("200 text/html; charset=utf-8")); #expect(page.contains("https://\(me.host):1/"))
    // The number is for comparing with the Mac's screen: the page, which anybody could imitate, does not give it.
    #expect(mine.number.count == 4); #expect(!page.contains(mine.number))
    let profile = get(48_871, "/ClockOffice.mobileconfig").stdout
    #expect(profile.hasSuffix("200 application/x-apple-aspen-config")); #expect(profile.contains("<string>ClockOffice \(mine.number)</string>"))
    #expect(!profile.contains("PRIVATE"))
    // Android: its own steps, and the bare certificate, compared by the start of its fingerprint.
    let android = Shell.run("/usr/bin/curl", ["-s", "-m", "4", "-A", "Mozilla/5.0 (Linux; Android 15; Pixel 8) Chrome/131.0 Mobile", "http://127.0.0.1:48871/"]).stdout
    #expect(android.contains("/ClockOffice.crt") && android.contains("CA certificate") && !android.contains("mobileconfig") && !android.contains(mine.fingerprint))
    let crt = Shell.run("/usr/bin/curl", ["-s", "-m", "4", "-o", "/dev/null", "-w", "%{http_code} %{content_type} %{size_download}", "http://127.0.0.1:48871/ClockOffice.crt"]).stdout
    #expect(crt == "200 application/x-x509-ca-cert \(cert.root!.count)"); #expect(mine.fingerprint == PhoneSetup.fingerprint(cert.root!) && mine.fingerprint.count == 11 && mine.fingerprint.contains(":"))
    for p in ["/page.p12", "/../page.p12", "/api/sessions", "/api/state", "/app.js"] { #expect(get(48_871, p).stdout.contains("404"), "\(p)") }
    mine.stop()
    #expect(get(48_871, "/").status != 0)
    let other = try PhoneSetup(cert: cert, me: me, open: "x", port: 48_872) { _ in false }; defer { other.stop() }
    #expect(get(48_872, "/ClockOffice.mobileconfig").stdout.contains("000"))
}

@Test func notificationsAreTurnedOnBehindThePasscode() throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    let push = PhonePush(file: tempFile()) { _ in 201 }; d.push = push
    let body = #"{"endpoint":"https://web.push.apple.com/abc"}"#
    for c in [nil, "x"] as [String?] {
        #expect(d.answered(ask("GET", "/api/push", cookie: c)).status == 401)
        for p in ["/api/push", "/api/push/off"] { #expect(d.answered(ask("POST", p, cookie: c, body: body)).status == 401) }
    }
    let t = token(g.unlock("482913"))!
    #expect(String(decoding: d.answered(ask("GET", "/api/push", cookie: t)).body, as: UTF8.self).contains(push.publicKey!))
    for bad in ["", "{}", #"{"endpoint":"https://evil.example/x"}"#, #"{"endpoint":"http://127.0.0.1:47863/hook"}"#] { #expect(d.answered(ask("POST", "/api/push", cookie: t, body: bad)).status == 400, "\(bad)") }
    #expect(!push.isOn)
    #expect(d.answered(ask("POST", "/api/push", cookie: t, body: body)).status == 200); #expect(push.isOn)
    #expect(d.answered(ask("POST", "/api/push/off", cookie: t, body: body)).status == 200); #expect(!push.isOn)
    // The part that runs on the phone by itself is open to see, and holds nothing of any session.
    let w = String(decoding: d.answered(ask("GET", "/sw.js")).body, as: UTF8.self)
    #expect(w.contains("A session needs you")); #expect(!w.contains("Put it live"))
}

// MARK: files from the phone, pictures to it

private func png(_ side: Int = 40) -> Data {
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: side, height: side))
    let d = NSMutableData(), w = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(w, c.makeImage()!, nil); CGImageDestinationFinalize(w)
    return d as Data
}
private func upload(_ d: PhoneDoor, _ name: String, _ body: Data, cookie: String?, origin: String? = nil) -> PhoneDoor.Response {
    var r = ask("POST", "/api/upload", cookie: cookie, origin: origin, query: ["name": name]); r.body = body; return d.answered(r)
}
private func fileId(_ r: PhoneDoor.Response) -> String? { ((try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any])?["file"] as? String }

@Test func aFileIsTakenOnlyFromAnUnlockedPhoneThatMayAnswer() throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    let folder = tempFile().deletingLastPathComponent().appendingPathComponent("phone"), acts = Acts()
    d.files = PhoneFiles(folder: folder); d.act = { a, told in acts.add(a); told(nil) }
    d.update([sample()], choices: ["s1": PhoneChoice(canType: true)], answering: true, limited: false)
    #expect(upload(d, "a.png", png(), cookie: nil).status == 401); #expect(upload(d, "a.png", png(), cookie: "x").status == 401)
    let t = token(g.unlock("482913"))!
    #expect(upload(d, "a.png", png(), cookie: t, origin: "https://evil.example").status == 404)
    d.update([sample()], choices: [:], answering: false, limited: false)
    #expect(fileId(upload(d, "a.png", png(), cookie: t)) == nil)
    d.update([sample()], choices: ["s1": PhoneChoice(canType: true)], answering: true, limited: false)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    // Not what it is called, not a kind a session reads, or nothing at all.
    for (n, b) in [("a.png", Data("#!/bin/sh".utf8)), ("run.sh", Data("x".utf8)), ("a.app", Data("x".utf8)), ("page.html", Data("x".utf8)), ("noname", Data("x".utf8)), ("a.pdf", Data()), ("", png())] { #expect(fileId(upload(d, n, b, cookie: t)) == nil, "\(n)") }
    // A name never says where a file goes.
    for n in ["../../../evil.txt", "/etc/passwd.txt", "a/../../b.txt", "$(touch x).txt", "é 'quote\" (1).txt", "….txt", String(repeating: "long", count: 60) + ".txt", "picture.PNG"] {
        #expect(fileId(upload(d, n, n.hasSuffix("PNG") ? png() : Data("words".utf8), cookie: t)) != nil, "\(n)")
    }
    let made = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(made.count == 8); #expect(made.allSatisfy { $0.range(of: #"^[A-Za-z0-9_-]{1,60}\.(txt|png)$"#, options: .regularExpression) != nil }, "\(made)")
    #expect(try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(made[0]).path)[.posixPermissions] as? Int == 0o600)
    // Along with a message: by the name the Mac gave, and no other.
    let id = fileId(upload(d, "shot.png", png(), cookie: t))!
    func reply(_ files: String) -> (ok: Bool, problem: String?) { said(d.answered(ask("POST", "/api/reply", cookie: t, body: #"{"id":"s1","mark":"m","asking":true,"text":"","files":\#(files)}"#))) }
    for bad in [#"["/etc/passwd"]"#, #"["../x"]"#, #"["\#(id)","nope"]"#, #"["\#(id)","\#(id)","\#(id)","\#(id)","\#(id)"]"#] { #expect(!reply(bad).ok, "\(bad)") }
    #expect(acts.all.isEmpty); #expect(reply(#"["\#(id)"]"#).ok)
    guard case let .reply(_, _, _, _, files)? = acts.all.first else { Issue.record("no reply"); return }
    #expect(files.count == 1 && files[0].hasPrefix(folder.path + "/Phone-") && files[0].hasSuffix(".png"))
}

@Test func onlyAnUnlockedPhoneCanSendMuchAndThatArrivesWhole() throws {
    let g = gate(), cert = PhoneCert(folder: tempFile().deletingLastPathComponent().appendingPathComponent("cert")); try cert.make(host: me.host)
    let d = PhoneDoor(gate: g, icon: nil, who: { _ in me.login }) { _, _ in [] }; defer { d.stop() }
    let folder = tempFile().deletingLastPathComponent().appendingPathComponent("phone"); d.files = PhoneFiles(folder: folder)
    d.update([], answering: true, limited: false)
    let port = try d.start(me: me, port: 0, identity: try cert.identity())
    func post(_ size: Int, _ path: String, _ t: String?) -> String {
        let f = tempFile().path; FileManager.default.createFile(atPath: f, contents: Data(repeating: 97, count: size))
        return Shell.run("/usr/bin/curl", ["-sk", "-m", "20", "--http1.1", "--resolve", "\(me.host):\(port):127.0.0.1", "-o", "/dev/null", "-w", "%{http_code}", "-H", "Origin: https://\(me.host):\(port)", "-H", "X-ClockOffice: phone", "-H", "Expect:"]
            + (t.map { ["-H", "Cookie: __Host-clockoffice=\($0)"] } ?? []) + ["--data-binary", "@" + f, "https://\(me.host):\(port)\(path)"], timeout: 25).stdout
    }
    #expect(post(100_000, "/api/upload?name=a.txt", nil) == "413")
    let t = token(g.unlock("482913"))!
    #expect(post(100_000, "/api/reply", t) == "413"); #expect(post(PhoneFiles.limit + 1, "/api/upload?name=a.txt", t) != "200") // refused while it is still being sent
    #expect(post(6_000_000, "/api/upload?name=big.txt", t) == "200")
    let f = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    #expect(try Data(contentsOf: f).count == 6_000_000)
}

@Test func thePhoneGetsThePicturesOfTheConversationAndNoOtherFile() throws {
    let dir = tempFile().deletingLastPathComponent(), shot = dir.appendingPathComponent("shot.png"), fake = dir.appendingPathComponent("fake.png"), secret = dir.appendingPathComponent("secret.txt")
    try png(3000).write(to: shot); try Data("my secret".utf8).write(to: fake); try Data("my secret".utf8).write(to: secret)
    let g = gate(), d = PhoneDoor(gate: g, icon: nil, who: { _ in me.login }) { _, _ in [Turn(id: "t", who: .you, text: "see", pictures: [shot.path, fake.path, secret.path, "/nope.png"])] }
    defer { d.stop() }
    d.update([sample()], limited: false); here.set(d, try d.start(me: me, port: 0, identity: nil))
    let t = token(g.unlock("482913"))!
    func get(_ n: String, turn: String = "t", cookie: String? = t) -> PhoneDoor.Response { d.answered(ask("GET", "/api/picture", cookie: cookie, query: ["id": "s1", "turn": turn, "n": n])) }
    #expect(get("0").status == 404, "not before the conversation was given")
    _ = d.answered(ask("GET", "/api/conversation", cookie: t, query: ["id": "s1"]))
    #expect(get("0", cookie: nil).status == 401)
    let a = get("0"); #expect(a.status == 200 && a.type == "image/jpeg")
    let im = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(a.body as CFData, nil)!, 0, nil)!
    #expect(max(im.width, im.height) == 1400)
    for n in ["1", "2", "3", "4", "-1", "x", "/etc/passwd"] { #expect(get(n).status == 404, "\(n)") }
    #expect(get("0", turn: "../t").status == 404)
}

@Test func codeThatOnlyNamesASecretIsShownAndARealOneIsNot() {
    for fine in ["token=$(cat f.txt)", "export API_KEY=\"$MY_KEY\"", "const token = read()", "echo 'secret: '", "password=${DB_PASS}", "token = process.env.TOKEN"] { #expect(Redactor.redact(fine) == fine, "\(fine)") }
    for bad in ["password=hunter2", "token: \"abc123\"", "secret = $ecretWord1", "password=${X:-hunter2}", "password: $Ab12cd", "api_key = 'xyz987'"] { #expect(Redactor.redact(bad) != bad, "\(bad)") }
}

@Test func theLimitsReachThePhoneOnlyBehindThePasscode() throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    let u = UsageLimits(sessionPercent: 62, sessionResets: Date(timeIntervalSince1970: 1000), weekPercent: 24, at: Date(timeIntervalSince1970: 500))
    d.update([sample()], limited: false, usage: .init(on: true, limits: u, models: ["s1": "Opus 5.5"], contexts: ["s1": 72]))
    #expect(d.answered(ask("GET", "/api/usage")).status == 401)
    let before = d.lastLook, t = token(g.unlock("482913"))!
    let said = String(decoding: d.answered(ask("GET", "/api/usage", cookie: t)).body, as: UTF8.self)
    #expect(said.contains(#""percent":62"#)); #expect(said.contains(#""resets":1000"#)); #expect(!said.contains("s1"))
    #expect(d.lastLook == before)
    let list = String(decoding: d.answered(ask("GET", "/api/sessions", cookie: t)).body, as: UTF8.self)
    #expect(list.contains("Opus 5.5")); #expect(list.contains(#""context":72"#)); #expect(d.lastLook > before)
    // Switched off: no numbers, whatever was there.
    d.update([sample()], limited: false, usage: .init(on: false, limits: u))
    #expect(!String(decoding: d.answered(ask("GET", "/api/usage", cookie: t)).body, as: UTF8.self).contains("62"))
}

@Test func thePageComesInOnePieceAndItsPolicyNamesExactlyThat() throws {
    let page = PhonePage.whole
    #expect(!page.contains("/app.js")); #expect(!page.contains("/app.css"))
    #expect(page.contains("<script>" + PhonePage.js + "</script>")); #expect(page.components(separatedBy: "</script>").count == 2)
    let head = String(decoding: PhoneDoor.wire(.init(200)), as: UTF8.self)
    #expect(head.contains("script-src 'self' " + PhonePage.hashes.js)); #expect(!head.contains("unsafe"))
}

@Test func aWaitingPhoneHearsAtOnceThatTheMacGoes() async throws {
    let g = gate(), (d, _) = try door(g); defer { d.stop() }
    d.partingWait = 5
    #expect(!d.part("asleep"))
    let hears = Task.detached { String(decoding: d.answered(ask("GET", "/api/parting")).body, as: UTF8.self) }
    var told = false
    for _ in 0..<100 where !told { try await Task.sleep(nanoseconds: 20_000_000); told = d.part("asleep") }
    #expect(await hears.value == #"{"why":"asleep"}"#)
    d.partingWait = 0.05
    #expect(String(decoding: d.answered(ask("GET", "/api/parting")).body, as: UTF8.self) == "{}")
    #expect(d.answered(ask("GET", "/api/parting", mark: false)).status == 404)
}

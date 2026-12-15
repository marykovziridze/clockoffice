import Foundation
import Testing
@testable import ClockOfficeCore

private func folder() throws -> URL {
    let d = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("pages-\(UUID().uuidString)/site/deep")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}
private func put(_ text: String, _ at: URL) throws { try FileManager.default.createDirectory(at: at.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(text.utf8).write(to: at) }
private func web(_ u: String) -> LocalPage { .web(URL(string: u)!) }

@Test func thePagesASessionOpenedAreFound() throws {
    let d = try folder(), page = d.appendingPathComponent("my page.html"), plain = d.appendingPathComponent("index.html")
    try put("x", page); try put("x", plain); try put("x", d.appendingPathComponent("run.sh"))
    func opened(_ c: String) -> [LocalPage] { LocalPage.opened(command: c, folder: d.path) }
    let p = LocalPage.file(page.path), i = LocalPage.file(plain.path)
    for (c, want) in [
        ("open -a Safari \"http://localhost:8123/a/index.html?x=1&y=2\"", [web("http://localhost:8123/a/index.html?x=1&y=2")]),
        ("python3 -m http.server 8123 >/dev/null 2>&1 & sleep 1; open http://127.0.0.1:8123/", [web("http://127.0.0.1:8123/")]),
        ("P=8123; open \"http://localhost:$P/\" && echo ok", [web("http://localhost:8123/")]),
        ("open index.html", [i]), ("open -a \"Google Chrome\" '\(page.path)' 2>/dev/null", [p]), ("cd / && open \(plain.path)", [i]),
        ("cd ../deep && open ./index.html", [i]), ("open my\\ page.html index.html", [p, i]), ("open file://\(plain.path)", [i]),
        ("cat <<'EOF' > n.txt\nopen index.html\nit's\nEOF\necho done", []),
        ("echo open index.html", []), ("# open index.html", []), ("open -a Safari https://example.com/index.html", []), ("open \"$URL\"", []), ("open $(ls *.html)", []),
        ("open run.sh", []), ("open gone.html", []), ("open .", []), ("open 'http://localhost:8123", [web("http://localhost:8123")]),
        ("open http://localhost:47863/", []), ("open http://localhost:47865/", []), ("open http://127.0.0.1:47821/", []), ("open http://localhost.evil.example/", []),
        ("open http://localhost@evil.example/", []), ("open http://192.168.1.1/", []), ("open https://localhost:8123/", []),
    ] as [(String, [LocalPage])] { #expect(opened(c) == want, "\(c)") }
    #expect(LocalPage.named(in: "It's at `\(plain.path)`, and (\(plain.path)). Not /nope/x.html, nor \(d.path)/run.sh") == [i])
    #expect(LocalPage.opened(tool: "mcp__Claude_Browser__preview_start", input: ["url": "http://localhost:3000"], folder: nil) == [web("http://localhost:3000")])
    #expect(web("http://localhost:8123/index.html").name == "localhost:8123"); #expect(i.name == "deep/index.html"); #expect(p.name == "my page.html")
}

@Test func anOpenedPageGoesWithTheMessageThatTellsOfIt() throws {
    let d = try folder(), page = d.appendingPathComponent("index.html"); try put("x", page)
    func line(_ type: String, _ content: Any, _ id: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["type": type, "uuid": id, "cwd": d.path, "message": ["role": type, "content": content]]), as: UTF8.self)
    }
    func tool(_ c: String) -> [String: Any] { ["type": "tool_use", "name": "Bash", "input": ["command": c]] }
    func text(_ t: String) -> [String: Any] { ["type": "text", "text": t] }
    let f = d.appendingPathComponent("s.jsonl")
    try put([line("user", "make it", "u1"), line("assistant", [tool("open index.html")], "a1"), line("assistant", [text("It's open in Safari now.")], "a2"),
             line("user", "and now?", "u2"), line("assistant", [text("Looking.")], "a3"), line("assistant", [tool("open http://localhost:8123/")], "a4"), line("assistant", [text("Done.")], "a5"),
             line("user", "thanks", "u3"), line("assistant", [text("You're welcome.")], "a6")].joined(separator: "\n") + "\n", f)
    let turns = Transcript.recent(file: f.path, limit: 20).filter { $0.who == .assistant }
    #expect(turns.map(\.text) == ["It's open in Safari now.", "Done.", "You're welcome."])
    #expect(turns.map(\.pages) == [[.file(page.path)], [web("http://localhost:8123/")], []])
}

@Test func aPageBringsOnlyWhatPagesAreMadeOfFromItsOwnFolder() throws {
    let d = try folder(), page = d.appendingPathComponent("index.html").path
    for f in ["index.html", "a.css", "img/b.png", "notes.txt", "data.json", ".env", ".git/c.js", "key.pem"] { try put("x", d.appendingPathComponent(f)) }
    try put("x", d.deletingLastPathComponent().appendingPathComponent("up.css"))
    try FileManager.default.createSymbolicLink(atPath: d.appendingPathComponent("out.css").path, withDestinationPath: d.deletingLastPathComponent().appendingPathComponent("up.css").path)
    func f(_ t: String, _ p: String = page, home: String = "/Users/nobody") -> String? { PhonePages.file(t, of: p, home: home) }
    #expect(f("/index.html") == page); #expect(f("/a.css?v=2") == d.path + "/a.css"); #expect(f("/img/b.png") == d.path + "/img/b.png")
    for bad in ["/", "/notes.txt", "/data.json", "/.env", "/.git/c.js", "/key.pem", "/../up.css", "/%2e%2e/up.css", "/..%2fup.css", "/img/../../up.css", "/out.css", "//etc/passwd", "/img", "/a%00.css"] { #expect(f(bad) == nil, "\(bad)") }
    // From Downloads or the home folder itself: the page, and nothing next to it.
    for home in [d.path, d.deletingLastPathComponent().path] { #expect(f("/index.html", home: home) == page); #expect(f("/a.css", home: home) == nil) }
}

@Test func whatAPageSaysIsPutInOrderForThePhone() {
    func r(_ t: String, _ up: Bool = false) -> String? { PhonePages.reply(t, local: "localhost:8123", upgrade: up)?.text }
    let t = r("HTTP/1.0 200 OK\r\nContent-Type: text/html\r\nSet-Cookie: __Host-clockoffice=x; Path=/\r\nSet-Cookie: __host-ClockOffice-page=x\r\nSet-Cookie: mine=1\r\nClear-Site-Data: \"*\"\r\nStrict-Transport-Security: max-age=1\r\nCache-Control: max-age=999")!
    #expect(t.hasPrefix("HTTP/1.1 200 OK\r\n")); #expect(t.contains("Set-Cookie: mine=1\r\n")); #expect(!t.lowercased().contains("clockoffice"))
    #expect(!t.contains("Clear-Site-Data") && !t.contains("Strict-") && !t.contains("999") && t.contains("Cache-Control: no-store"))
    #expect(r("HTTP/1.1 302 Found\r\nLocation: http://localhost:8123/in?a=1")!.contains("Location: /in?a=1\r\n"))
    #expect(r("HTTP/1.1 302 Found\r\nLocation: http://localhost:8123//evil.example")!.contains("Location: /evil.example\r\n"))
    #expect(r("HTTP/1.1 302 Found\r\nLocation: https://example.com/")!.contains("Location: https://example.com/"))
    #expect(r("HTTP/1.1 101 Switching Protocols") == nil); #expect(r("nonsense") == nil)
}

@Test func thePageAddressLetsInOnlyTheUnlockedPhoneAndOnlyThePageItTapped() throws {
    // A small server that tells what it was asked.
    let d = try folder(), script = d.appendingPathComponent("s.py"), log = d.appendingPathComponent("asked.txt")
    try put("""
    import http.server,sys
    class H(http.server.BaseHTTPRequestHandler):
        protocol_version='HTTP/1.1'
        def go(s):
            n=int(s.headers.get('content-length') or 0); b=s.rfile.read(n)
            open(sys.argv[1],'a').write(s.command+' '+s.path+' '+str(len(b))+' '+repr(dict(s.headers))+'\\n')
            o=b'hello '*20000; s.send_response(200); s.send_header('Content-Length',str(len(o))); s.end_headers(); s.wfile.write(o)
        do_GET=do_POST=go
        def log_message(s,*a): pass
    h=http.server.HTTPServer(('127.0.0.1',0),H); print(h.server_port,flush=True); h.serve_forever()
    """, script)
    let py = Process(), out = Pipe(); py.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); py.arguments = [script.path, log.path]; py.standardOutput = out
    try py.run(); defer { py.terminate() }
    let port = Int(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))!

    let me = Tailnet.Me(host: "mac.test-tail.ts.net", login: "m@example.com", address: "127.0.0.1")
    let gate = PhoneGate(file: d.appendingPathComponent("code.json"), rounds: 1000); #expect(gate.set("482913"))
    let cert = PhoneCert(folder: d.appendingPathComponent("cert")); try cert.make(host: me.host)
    final class May: @unchecked Sendable { var yes = false }
    let may = May(), pages = PhonePages(gate: gate) { may.yes }; defer { pages.stop() }
    try pages.start(me: me, identity: try cert.identity()) { _ in true }
    let jar = d.appendingPathComponent("jar").path
    var root = ""
    func get(_ url: String, _ more: [String] = [], write: String = "%{http_code}") -> (code: String, body: String) {
        let at = URLComponents(string: url)!.port!
        let o = Shell.run("/usr/bin/curl", ["-sk", "-m", "15", "--resolve", "\(me.host):\(at):127.0.0.1", "-w", "\n" + write] + more + [url], timeout: 20).stdout
        let cut = o.range(of: "\n", options: .backwards)!; return (String(o[cut.upperBound...]), String(o[..<cut.lowerBound]))
    }
    func unlock() -> String { guard case .open(let t) = gate.unlock("482913") else { return "" }; return t }
    /// The ticket for a page; `root` is then that page's own address.
    func show(_ p: LocalPage, _ t: String) -> String { let a = pages.address(for: p, unlock: t)!; root = "https://\(me.host):\(URLComponents(string: a)!.port!)"; return a }
    let with = ["-b", jar, "-c", jar]

    let t = unlock(), a = show(web("http://localhost:\(port)/in/index.html?q=1"), t)
    #expect(get(root + "/").code == "401"); #expect(get(root + "/__clockoffice/nope").code == "403")
    let first = get(a, with + ["-L"]); #expect(first.code == "200" && first.body.count == 120_000)
    #expect(get(a, with).code == "403", "a ticket works once"); #expect(get(root + "/other").code == "401", "without its key")
    #expect(get(root + "/x", with + ["-H", "Host: evil.example"]).code == "403"); #expect(get(root + "/sw.js", with + ["-H", "Service-Worker: script"]).code == "404")
    let key = try String(contentsOfFile: jar, encoding: .utf8).split(separator: "\n").last!.split(separator: "\t").last!
    #expect(get(root + "/c", ["-H", "Cookie: __Host-clockoffice=secret; own=1; __Host-clockoffice-page=\(key)"]).code == "200")
    let send = ["-X", "POST", "--data", String(repeating: "x", count: 300_000), "-H", "Expect:"]
    // Refused ones small: a refusal before a big body is read ends in a reset, which curl reports as no answer.
    let ask = ["-X", "POST", "--data", "x"]
    #expect(get(root + "/p", with + ask + ["-H", "Origin: " + root]).code == "403", "answering is off"); may.yes = true
    #expect(get(root + "/p", with + ask + ["-H", "Origin: https://evil.example"]).code == "403"); #expect(get(root + "/p", with + ask).code == "403")
    #expect(get(root + "/p", with + send + ["-H", "Origin: " + root]).code == "200")
    // Only the page itself, or a tap that opens it: another page on the phone (the one before, at a port of its own) gets nothing.
    #expect(get(root + "/c", with + ["-H", "Sec-Fetch-Site: same-site", "-H", "Sec-Fetch-Mode: cors", "-H", "Sec-Fetch-Dest: empty"]).code == "403")
    #expect(get(root + "/c", with + ["-H", "Sec-Fetch-Site: cross-site", "-H", "Sec-Fetch-Mode: navigate", "-H", "Sec-Fetch-Dest: document"]).code == "403")
    #expect(get(root + "/c", with + ["-H", "Sec-Fetch-Site: same-site", "-H", "Sec-Fetch-Mode: navigate", "-H", "Sec-Fetch-Dest: iframe"]).code == "403")
    #expect(get(root + "/c", with + ["-H", "Sec-Fetch-Site: same-site", "-H", "Sec-Fetch-Mode: navigate", "-H", "Sec-Fetch-Dest: document"]).code == "200")
    #expect(get(root + "/c", with + ["-H", "Sec-Fetch-Site: same-origin", "-H", "Sec-Fetch-Mode: cors", "-H", "Sec-Fetch-Dest: empty"]).code == "200")
    let asked = try String(contentsOf: log, encoding: .utf8)
    #expect(asked.contains("GET /in/index.html?q=1 ") && asked.contains("POST /p 300000 ") && asked.contains("'Host': 'localhost:\(port)'") && asked.contains("'Origin': 'http://localhost:\(port)'") && asked.contains("own=1"))
    #expect(!asked.contains("secret") && !asked.lowercased().contains("clockoffice") && !asked.contains("evil"))

    // Another page takes its place; the first is not seen any more.
    let file = d.appendingPathComponent("my page.html"); try put("<p>file</p>", file); try put("{}", d.appendingPathComponent("data.json")); try put("p{}", d.appendingPathComponent("a.css"))
    let before = root, ticket = show(.file(file.path), t)
    #expect(root != before); #expect(get(before + "/in/index.html", with).code == "000", "the page before closed with its port")
    let start = get(ticket, with, write: "%{redirect_url}").code, fkey = String(URLComponents(string: start)!.path.split(separator: "/")[0])
    #expect(start.hasSuffix("/\(fkey)/my%20page.html") && fkey.count == 64)
    let shown = get(start, with + ["-i"]).body
    #expect(shown.hasSuffix("<p>file</p>") && shown.contains("Content-Security-Policy: sandbox allow-scripts"), "an origin of no one")
    #expect(get(root + "/a.css", with).code == "401", "a sandboxed page sends no cookie: the key is in its address")
    let froot = root + "/" + fkey
    #expect(get(froot + "/in/index.html", with).code == "404"); #expect(get(froot + "/data.json", with).code == "404"); #expect(get(froot + "/a.css").body == "p{}")
    #expect(get(froot + "/a.css", ["-H", "Sec-Fetch-Dest: empty"]).code == "404"); #expect(get(froot + "/a.css", ["-H", "Range: bytes=1-"]).body == "{}")
    // Locked: nothing, neither with the key nor with a ticket from before.
    let late = show(.file(file.path), t), lroot = root; gate.lockNow()
    #expect(get(lroot + "/\(fkey)/my%20page.html").code == "401"); #expect(get(late, with).code == "403")
    // A server that stopped says so.
    py.terminate(); py.waitUntilExit()
    let gone = get(show(web("http://localhost:\(port)/"), unlock()), with + ["-L"]); #expect(gone.code == "502" && gone.body.contains("isn't running"))
}

@Test func longOddTextIsSearchedForPagesQuickly() {
    let t = Date()
    for s in ["/a.b-c+d@e", "/a/b", "a/", "/.html/", " /x", "/aaaaaaaaaa", "~/", ".html"] { _ = LocalPage.named(in: String(repeating: s, count: 20_000) + ".htmx .html") }
    for s in ["<<EOF\n", "open '", "\\\"", "open $", "\n\n  ", "a=b ", "${", "(open x;", "<<A\nopen b.html\n"] { _ = LocalPage.opened(command: String(repeating: s, count: 99_000 / s.count) + "open", folder: "/nope") }
    let took = Date().timeIntervalSince(t); #expect(took < 8, "\(took)")
}

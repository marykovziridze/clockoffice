import Foundation

/// A page a session opened on this Mac, or names in its words: one served by this Mac itself, or a page file.
enum LocalPage: Equatable, Sendable {
    /// "http://localhost:8123/index.html"
    case web(URL)
    /// The full path of an .html file that is there.
    case file(String)

    /// What the phone calls it.
    var name: String {
        switch self {
        case .web(let u):
            let last = u.lastPathComponent
            return ["", "/", "index.html"].contains(last) ? "\(u.host ?? "localhost"):\(u.port ?? 80)" : last
        case .file(let p):
            let u = URL(fileURLWithPath: p), last = u.lastPathComponent
            return last == "index.html" ? u.deletingLastPathComponent().lastPathComponent + "/" + last : last
        }
    }

    /// Only plain http, only this Mac, and never ClockOffice's own addresses: those answer whoever is on this Mac.
    static func web(_ text: String) -> LocalPage? {
        guard text.utf16.count <= 2000, let u = URL(string: text), u.scheme?.lowercased() == "http", u.user == nil, u.password == nil,
              let host = u.host?.lowercased(), host == "localhost" || host.hasSuffix(".localhost") || host == "0.0.0.0" || host == "::1" || host == "[::1]"
                || host.range(of: #"^127(\.\d{1,3}){3}$"#, options: .regularExpression) != nil else { return nil }
        let port = u.port ?? 80
        guard (1...65_535).contains(port), !(47_800...47_899).contains(port),
              !(Int(Edition.current.port)...Int(Edition.current.port) + 9).contains(port) else { return nil }
        return .web(u)
    }

    static func file(_ path: String, in folder: String?) -> LocalPage? {
        var p = path
        if p.hasPrefix("file://") { guard let u = URL(string: p), u.isFileURL else { return nil }; p = u.path }
        if p == "~" || p.hasPrefix("~/") { p = NSHomeDirectory() + p.dropFirst(1) }
        if !p.hasPrefix("/") { guard let folder, folder.hasPrefix("/") else { return nil }; p = folder + "/" + p }
        p = (p as NSString).standardizingPath
        var dir: ObjCBool = false
        guard ["html", "htm"].contains((p as NSString).pathExtension.lowercased()), FileManager.default.fileExists(atPath: p, isDirectory: &dir), !dir.boolValue else { return nil }
        return .file(p)
    }

    // MARK: In what a session did

    /// The pages a tool call opened: the Mac's `open` in a command, or Claude's own browser sent to a page.
    static func opened(tool: String, input: [String: Any], folder: String?) -> [LocalPage] {
        if tool == "Bash" {
            guard let c = input["command"] as? String, c.utf8.count < 100_000, c.contains("open") else { return [] }
            return opened(command: c, folder: folder)
        }
        if tool.hasSuffix("__preview_start") || tool.hasSuffix("__navigate"), let u = input["url"] as? String { return web(u).map { [$0] } ?? [] }
        return []
    }

    /// A command without the texts it carries ("<<EOF … EOF"): nothing in those was run. One pass, however long.
    private static func withoutTexts(_ command: String) -> String {
        var out: [Substring] = [], until: String?
        for line in command.split(separator: "\n", omittingEmptySubsequences: false) {
            if let end = until { if line.trimmingCharacters(in: .whitespaces) == end { until = nil }; continue }
            out.append(line)
            guard let at = line.range(of: "<<") else { continue }
            let mark = line[at.upperBound...].drop { "-'\" ".contains($0) }.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            if !mark.isEmpty, !line[at.upperBound...].hasPrefix("<") { until = String(mark) }
        }
        return out.joined(separator: "\n")
    }

    /// Reads a command as the shell would, as far as needed to know what `open` was given. What it can't tell (a
    /// value worked out while it ran) is left out.
    static func opened(command: String, folder: String?) -> [LocalPage] {
        var out: [LocalPage] = [], at = folder, known = ["HOME": NSHomeDirectory()]
        for var words in commands(withoutTexts(command)) {
            func full(_ w: Word) -> String? {
                var s = "", rest = Substring(w.text)
                if w.plain { return w.text }
                while let d = rest.firstIndex(of: "$") {
                    s += rest[..<d]; rest = rest[rest.index(after: d)...]
                    let braces = rest.hasPrefix("{"); if braces { rest = rest.dropFirst() }
                    let name = String(rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
                    rest = rest.dropFirst(name.count)
                    if braces { guard rest.hasPrefix("}") else { return nil }; rest = rest.dropFirst() }
                    guard let v = known[name] else { return nil }
                    s += v
                }
                return s.contains("`") || rest.contains("`") ? nil : s + rest
            }
            while let w = words.first, let eq = w.text.firstIndex(of: "="), eq != w.text.startIndex,
                  w.text[..<eq].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) {
                let name = String(w.text[..<eq])
                known[name] = full(Word(text: String(w.text[w.text.index(after: eq)...]), plain: w.plain))
                words.removeFirst()
            }
            guard let verb = words.first?.text else { continue }
            let rest = Array(words.dropFirst())
            if verb == "cd", let to = rest.first.flatMap(full) {
                let p = to.hasPrefix("~") ? NSHomeDirectory() + to.dropFirst(1) : to
                at = p.hasPrefix("/") ? p : at.map { $0 + "/" + p }
            } else if verb == "open" || verb == "/usr/bin/open" {
                var skip = false
                for w in rest {
                    if skip { skip = false; continue }
                    if w.text.hasPrefix("-") { if ["-a", "-b"].contains(w.text) { skip = true }; if w.text == "--args" { break }; continue }
                    guard let t = full(w), let p = web(t) ?? (t.contains("://") && !t.hasPrefix("file://") ? nil : file(t, in: at)), !out.contains(p) else { continue }
                    out.append(p)
                }
            }
        }
        return out
    }

    /// A word of a command; `plain`: in single quotes, so a "$" in it means itself.
    struct Word { var text: String, plain: Bool }
    private static func commands(_ text: String) -> [[Word]] {
        var out: [[Word]] = [[]], word = "", any = false, plain = false, quote: Character?
        var it = Array(text)[...]
        func flush() { if any { out[out.count - 1].append(Word(text: word, plain: plain)) }; word = ""; any = false; plain = false }
        while let c = it.popFirst() {
            if let q = quote {
                if c == q { quote = nil } else if c == "\\", q == "\"", let n = it.first, "\"\\$`".contains(n) { word.append(n); it.removeFirst() } else { word.append(c) }
                continue
            }
            switch c {
            case "'", "\"": quote = c; any = true; if c == "'" { plain = true }
            case "\\": if let n = it.popFirst(), n != "\n" { word.append(n); any = true }
            case " ", "\t": flush()
            case ";", "&", "|", "\n", "(", ")": flush(); if !out[out.count - 1].isEmpty { out.append([]) }
            case "#" where !any: while let n = it.first, n != "\n" { _ = n; it.removeFirst() }
            case ">", "<": flush(); word = String(c); any = true; flush()
            default: word.append(c); any = true
            }
        }
        flush()
        return out
    }

    // MARK: In its words

    /// The page files a message names by their full path (without spaces in it). One pass, however long the text.
    static func named(in text: String) -> [LocalPage] {
        guard text.contains(".htm") || text.contains(".HTM") else { return [] }
        var out: [LocalPage] = [], tries = 0
        for word in text.split(whereSeparator: { !($0.isLetter || $0.isNumber || "_./@+-~".contains($0)) }) where word.hasPrefix("/") || word.hasPrefix("~/") {
            let path = word.reversed().drop { $0 == "." }.reversed(), low = String(path.suffix(5)).lowercased()
            guard path.count < 1000, low.hasSuffix(".html") || low.hasSuffix(".htm"), tries < 20 else { continue }
            tries += 1
            if let p = file(String(path), in: nil), !out.contains(p) { out.append(p) }
        }
        return out
    }
}

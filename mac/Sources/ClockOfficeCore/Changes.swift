import Foundation

/// What is changed in a session's folder and not yet committed, for reading on the phone. Git is only asked, never told
/// to do anything: no lock is taken, and no program a repository's own settings name is run for a difference.
public struct Changes: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        /// "changed", "new", "deleted" or "renamed".
        public var path: String, kind: String, added: Int, removed: Int
        /// The lines, each with git's own sign before it; nil when they are not shown, and `why` says so.
        public var lines: [String]?, why: String?
        /// A picture's place on this Mac stays here; the phone gets a name for it (`PhoneDoor`).
        var picture: String? = nil
        public var look: PhoneDoor.Look? = nil
        enum CodingKeys: String, CodingKey { case path, kind, added, removed, lines, why, look }
    }
    public var files: [File], added: Int, removed: Int
    /// More files than are named here.
    public var more: Int

    static let perFile = 600, inAll = 5000, fileLimit = 200
    private static let empty = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// Nil: the folder is not in a git repository, or git did not answer in time.
    public static func read(in folder: String, home: String = NSHomeDirectory()) -> Changes? {
        func git(_ args: [String]) -> String? {
            let quiet = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.quotepath=false", "-C", folder]
            let r = Shell.run("/usr/bin/git", quiet + args, env: ["HOME": home, "PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"], timeout: 8)
            return r.status == 0 ? r.stdout : nil
        }
        guard git(["rev-parse", "--is-inside-work-tree"])?.hasPrefix("true") == true else { return nil }
        let base = git(["rev-parse", "--verify", "-q", "HEAD"]) == nil ? empty : "HEAD"
        guard let diff = git(["diff", base, "--relative", "--no-color", "--no-ext-diff", "--no-textconv", "-M", "--src-prefix=a/", "--dst-prefix=b/"]),
              let loose = git(["ls-files", "--others", "--exclude-standard", "-z"]) else { return nil }
        var all = parse(diff, folder: folder)
        for path in loose.split(separator: "\0").map(String.init) where !path.hasSuffix("/") {
            guard all.count < 2000 else { break }
            all.append(new(path, folder: folder, read: all.count < fileLimit))
        }
        var room = inAll
        let sums = (all.reduce(0) { $0 + $1.added }, all.reduce(0) { $0 + $1.removed })
        let shown = all.prefix(fileLimit).map { f -> File in
            var f = f
            if secret(f.path) { f.lines = nil; f.why = "Not shown: this kind of file often holds secrets." }
            guard let l = f.lines else { return f }
            let take = min(l.count, perFile, room)
            room -= take
            f.lines = l.prefix(take).map { PhoneAsk.plain(Redactor.redact(String($0.prefix(1000)))) }
            if take < l.count { f.why = "\(l.count - take) more line\(l.count - take == 1 ? "" : "s"), on your Mac." }
            return f
        }
        return Changes(files: shown, added: sums.0, removed: sums.1, more: max(0, all.count - shown.count))
    }

    /// Files whose words are never shown, whatever is in them.
    static func secret(_ path: String) -> Bool {
        let n = (path as NSString).lastPathComponent.lowercased(), e = (n as NSString).pathExtension
        return n.hasPrefix(".env") || ["pem", "key", "p12", "pfx", "keychain", "jks"].contains(e) || n.hasPrefix("id_rsa") || n.hasPrefix("id_ed25519")
            || ["credentials", "credentials.json", ".netrc", ".npmrc", ".pypirc", "secrets.json", "secrets.yml", "secrets.yaml"].contains(n)
    }

    private static func picture(_ path: String, _ folder: String) -> String? {
        let p = folder + "/" + path
        return Linker.pictureTypes.contains((path as NSString).pathExtension.lowercased()) && FileManager.default.fileExists(atPath: p) ? p : nil
    }

    private static func new(_ path: String, folder: String, read: Bool) -> File {
        var f = File(path: path, kind: "new", added: 0, removed: 0, picture: picture(path, folder))
        let full = folder + "/" + path
        // A link is named, never followed: it can lead out of the folder.
        guard f.picture == nil, read, let a = try? FileManager.default.attributesOfItem(atPath: full), a[.type] as? FileAttributeType == .typeRegular else { return f }
        guard (a[.size] as? Int ?? .max) <= 400_000, let d = FileManager.default.contents(atPath: full), !d.prefix(8000).contains(0), let s = String(data: d, encoding: .utf8) else {
            f.why = "Not shown: not a text, or too long."; return f
        }
        var l = s.split(separator: "\n", omittingEmptySubsequences: false).map { "+" + $0 }
        if l.last == "+" { l.removeLast() }
        f.lines = l; f.added = l.count
        return f
    }

    static func parse(_ diff: String, folder: String) -> [File] {
        var out: [File] = [], body = false
        for raw in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.hasPrefix("diff --git ") {
                // The names come again on lines of their own; here they can't be told apart when one has " b/" in it.
                let half = raw.dropFirst("diff --git ".count), name = half.range(of: " b/", options: .backwards).map { String(half[$0.upperBound...]) } ?? String(half)
                out.append(File(path: name.hasSuffix("\"") ? String(name.dropLast()) : name, kind: "changed", added: 0, removed: 0, lines: []))
                body = false; continue
            }
            guard !out.isEmpty else { continue }
            let n = out.count - 1
            if raw.hasPrefix("@@") { if body { out[n].lines?.append("") }; body = true; continue }
            if body {
                if raw.hasPrefix("+") { out[n].added += 1 } else if raw.hasPrefix("-") { out[n].removed += 1 } else if !raw.hasPrefix(" ") { continue }
                out[n].lines?.append(String(raw))
            } else if raw.hasPrefix("new file") { out[n].kind = "new" }
            else if raw.hasPrefix("deleted file") { out[n].kind = "deleted" }
            else if raw.hasPrefix("rename to ") { out[n].kind = "renamed"; out[n].path = String(raw.dropFirst(10)) }
            else if raw.hasPrefix("Binary files") { out[n].lines = nil; out[n].why = "Not shown: not a text." }
        }
        for i in out.indices { if let p = picture(out[i].path, folder) { out[i].picture = p; out[i].lines = nil; out[i].why = nil } }
        return out
    }
}

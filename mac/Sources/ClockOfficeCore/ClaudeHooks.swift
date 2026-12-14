import Foundation

/// The optional link that lets ClockOffice show the words of a Claude Code dialog (a question with choices, or a
/// permission prompt). Claude Code keeps those words inside the session's window until the dialog is answered, so the
/// only way to see them from outside is a hook: a small command Claude Code runs itself, which posts the dialog to
/// this app on 127.0.0.1. It changes ~/.claude/settings.json, so it is off until the user switches it on in the menu.
/// Fail open: with the app closed the command fails in milliseconds and the session carries on untouched.
public enum ClaudeHooks {
    public static let marker = "x-clockoffice: hook"
    public static var command: String { command(.current) }
    static func command(_ e: Edition) -> String {
        "curl -s -m 2 -o /dev/null -H '\(marker)' -H 'content-type: application/json' --data-binary @- http://127.0.0.1:\(e.port)/hook || true"
    }
    /// The permission hook waits for the user's Allow or Deny and prints it for Claude Code. `-f` prints nothing on an
    /// error reply, so only a decision this app wrote can ever reach Claude Code; with the app closed it fails at once
    /// and the terminal's dialog decides, as without the hook.
    static func permissionCommand(_ e: Edition) -> String {
        // With the app closed the first try fails at once, and that is the end of it. A line that was open and broke
        // (the app was restarted or updated while a question waited) is picked up again: such a question used to lose
        // its answers on the phone (2026-12-14). It is tried for three minutes, while its session lives.
        "s=$(date +%s); i=$(cat); n=0; while :; do r=$(printf '%s' \"$i\" | curl -s -f -m \(permissionWait) -H '\(marker)' -H \"x-clockoffice-since: $s\" -H 'content-type: application/json' --data-binary @- http://127.0.0.1:\(e.port)/permission); c=$?; "
            + "[ $c -eq 0 ] && { printf '%s' \"$r\"; exit 0; }; case $c in 52|56|18) n=1;; 7) [ $n -gt 0 ] && n=$((n+1)) || exit 0;; *) exit 0;; esac; [ $n -lt 90 ] && kill -0 $PPID 2>/dev/null || exit 0; sleep 2; done"
    }
    /// Seconds the permission hook waits; Claude Code's own limit for it is set a little longer.
    /// Twelve hours: the user may be away and answer from their phone. Measured on 2.1.346 (2026-12-14): a request held
    /// for two hours still took its answer, and the terminal's own dialog works all the while.
    public static let permissionWait = 43_200
    /// A hook entry is this build's when it posts to this build's port. Two builds on one Mac each keep their own:
    /// told apart by the marker alone, switching the hooks on in one app took the other app's out.
    static func ours(_ command: String, _ e: Edition) -> Bool {
        command.contains(marker) && (command.contains("127.0.0.1:\(e.port)/hook") || command.contains("127.0.0.1:\(e.port)/permission"))
    }
    public static var settingsURL: URL { URL(fileURLWithPath: NSHomeDirectory() + "/.claude/settings.json") }

    /// On means this build's current entries are in place. An install from before permission prompts could be
    /// answered here (its permission hook only reported) reads as off, so one click on the switch brings it up to date.
    public static func isInstalled(at url: URL = settingsURL, edition: Edition = .current) -> Bool {
        guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath()),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hooks = o["hooks"] as? [String: Any] else { return false }
        func has(_ event: String, _ command: String) -> Bool {
            (hooks[event] as? [Any] ?? []).contains { entry in
                ((entry as? [String: Any])?["hooks"] as? [[String: Any]] ?? []).contains { $0["command"] as? String == command }
            }
        }
        return has("PreToolUse", Self.command(edition)) && has("PermissionRequest", permissionCommand(edition))
    }

    /// Entries of this build are there, in the form of an earlier version.
    public static func isOutdated(at url: URL = settingsURL, edition: Edition = .current) -> Bool {
        guard !isInstalled(at: url, edition: edition), let data = try? Data(contentsOf: url.resolvingSymlinksInPath()),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let hooks = o["hooks"] as? [String: Any] else { return false }
        return (hooks["PermissionRequest"] as? [Any] ?? []).contains { entry in
            ((entry as? [String: Any])?["hooks"] as? [[String: Any]] ?? []).contains { ours($0["command"] as? String ?? "", edition) }
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case unreadable, unexpectedShape, decimals
        public var errorDescription: String? {
            switch self {
            case .unreadable: return "Claude Code's settings file could not be read as JSON, so nothing was changed."
            case .unexpectedShape: return "The hooks section of Claude Code's settings has a shape this app does not know, so nothing was changed."
            case .decimals: return "Claude Code's settings contain decimal numbers that this app cannot rewrite exactly, so nothing was changed."
            }
        }
    }

    /// Adds (or with `on: false` removes) the two hook entries. The file is backed up first and written in one step;
    /// every other setting is kept as it was (key order and spacing are normalised). Anything it does not fully
    /// understand makes it stop without writing.
    public static func set(_ on: Bool, at link: URL = settingsURL, backups: URL, edition: Edition = .current) throws {
        let url = link.resolvingSymlinksInPath() // a linked settings file stays a link; its target is edited
        var root: [String: Any] = [:]
        var mode: Any?
        if FileManager.default.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Failure.unreadable }
            guard !hasDecimals(o) else { throw Failure.decimals }
            root = o
            mode = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss-SSS"
            try data.write(to: backups.appendingPathComponent("settings-\(f.string(from: Date()))-\(UUID().uuidString.prefix(4)).json"))
        }
        if let h = root["hooks"], !(h is [String: Any]) { throw Failure.unexpectedShape }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        // This build's command is taken out wherever it stands, and nothing else with it: a hook of the user's own
        // that sits in the same entry stays (the whole entry used to go), and so does every other event.
        for (event, value) in hooks {
            guard let list = value as? [Any] else { continue }
            let cleaned: [Any] = list.compactMap { entry in
                guard var e = entry as? [String: Any], let inner = e["hooks"] as? [[String: Any]],
                      inner.contains(where: { Self.ours($0["command"] as? String ?? "", edition) }) else { return entry }
                let rest = inner.filter { !Self.ours($0["command"] as? String ?? "", edition) }
                if rest.isEmpty { return nil }
                e["hooks"] = rest
                return e
            }
            hooks[event] = cleaned.isEmpty ? nil : cleaned
        }
        for (event, matcher) in [("PreToolUse", "AskUserQuestion" as String?), ("PermissionRequest", nil)] {
            if let existing = hooks[event], !(existing is [Any]) { throw Failure.unexpectedShape }
            var list = hooks[event] as? [Any] ?? []
            if on {
                let waits = event == "PermissionRequest"
                var entry: [String: Any] = ["hooks": [["type": "command",
                                                       "command": waits ? permissionCommand(edition) : command(edition),
                                                       "timeout": waits ? permissionWait + 10 : 3]]]
                if let matcher { entry["matcher"] = matcher }
                list.append(entry)
            }
            hooks[event] = list.isEmpty ? nil : list
        }
        root["hooks"] = hooks.isEmpty ? nil : hooks
        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // Proof before replacing: what will be written reads back as exactly the settings intended.
        guard let back = (try? JSONSerialization.jsonObject(with: out)) as? [String: Any],
              NSDictionary(dictionary: back).isEqual(to: root) else { throw Failure.unreadable }
        try out.write(to: url, options: .atomic)
        if let mode { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
    }

    /// JSON numbers such as 0.1 do not survive a read-and-write unchanged, so a file that has any is left alone.
    static func hasDecimals(_ any: Any) -> Bool {
        switch any {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return false }
            return n.doubleValue != n.doubleValue.rounded()
        case let a as [Any]: return a.contains(where: hasDecimals)
        case let o as [String: Any]: return o.values.contains(where: hasDecimals)
        default: return false
        }
    }
}

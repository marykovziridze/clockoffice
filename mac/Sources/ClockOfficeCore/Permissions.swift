import Foundation
import Network

/// Permission prompts answered from ClockOffice.
///
/// Claude Code runs a `PermissionRequest` hook the moment it is about to ask for permission. With the dialog switch
/// on, that hook posts the request to this app and waits for the reply on the same connection. While it waits, the
/// dialog is on screen in the terminal as always (measured on Claude Code 2.1.326, 2026-11-17):
/// - a click on Allow or Deny here becomes the hook's decision, and Claude Code closes its dialog;
/// - an answer typed in the terminal does NOT end the hook: it keeps waiting (verifier 1, re-measured 2026-11-17).
///   So the app checks the session is still waiting on this prompt before a click counts, and lets go of a request
///   once its session has moved on (Store) or a newer request arrives from the same session (below);
/// - with the app closed or quitting, the hook gets no decision and the terminal dialog decides.
/// So nothing is ever decided without a click, and the terminal stays a full way to answer.
/// Docs: code.claude.com/docs/en/hooks#permissionrequest (read 2026-11-17).
public final class PermissionDesk: @unchecked Sendable {
    public struct Ask: Sendable, Equatable {
        /// This app's own name for the request; a click answers exactly this one.
        public var id: String
        public var sessionId: String
        public var toolName: String
        /// The subagent that asks, when it is one (Claude Code's `agent_id`); nil for the session's main agent.
        public var agentId: String?
        /// When Claude Code asked. A request that comes back after a restart of the app keeps its own time.
        public var at: Date
        /// When it reached this app.
        public var arrived = Date()
        /// What the tool was asked to do, as Claude Code handed it over (JSON): what Allow would allow.
        public var input = Data()
    }

    private struct Open {
        var ask: Ask
        let conn: NWConnection
    }

    private let lock = NSLock()
    private var open: [String: Open] = [:]
    /// Called (on a background queue) when a request arrives or goes away.
    public var onChange: (@Sendable () -> Void)?
    /// How long a request is held before the app lets go of it (the hook's own limit is longer).
    let holdFor: TimeInterval

    public init(holdFor: TimeInterval = TimeInterval(ClaudeHooks.permissionWait - 20)) { self.holdFor = holdFor }

    /// Holds a hook's connection open until the user decides. False when the body is not a permission request.
    func park(_ body: Data, on conn: NWConnection, since: Date? = nil) -> Bool {
        guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let sid = o["session_id"] as? String, let tool = o["tool_name"] as? String else { return false }
        let agent = o["agent_id"] as? String
        let input = (o["tool_input"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let ask = Ask(id: UUID().uuidString, sessionId: sid, toolName: tool, agentId: agent, at: min(since ?? Date(), Date()), input: input)
        // One agent asks one permission at a time: its older request was answered in the terminal. Subagents of the
        // same session ask in parallel under the same session_id (verifier 1 of T-30, measured), so only the same
        // agent's older request is let go.
        lock.lock()
        let same = open.values.filter { $0.ask.sessionId == sid && $0.ask.agentId == agent }
        // One that comes back after a newer one of the same agent was answered in the meantime.
        if same.contains(where: { $0.ask.at > ask.at }) { lock.unlock(); Self.send(conn, Data()); return true }
        let older = same.map(\.ask.id)
        open[ask.id] = Open(ask: ask, conn: conn)
        lock.unlock()
        older.forEach(release)
        // The hook sends nothing more; the read ends when curl gives up or its session ends.
        watch(ask.id, conn)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + holdFor) { [weak self] in self?.release(ask.id) }
        onChange?()
        return true
    }

    private func watch(_ id: String, _ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            if done || error != nil { self?.forget(id); conn.cancel(); return }
            if data != nil { self?.watch(id, conn) }
        }
    }

    private func forget(_ id: String) {
        lock.lock(); let had = open.removeValue(forKey: id) != nil; lock.unlock()
        if had { onChange?() }
    }

    /// Lets go of a request without deciding: the terminal's dialog decides.
    func release(_ id: String) {
        lock.lock(); let o = open.removeValue(forKey: id); lock.unlock()
        guard let o else { return }
        Self.send(o.conn, Data())
        onChange?()
    }

    /// Breaks every line without a word (the app is quitting): the hooks come back when it is up again (`ClaudeHooks`).
    public func dropAll() {
        lock.lock(); let all = Array(open.values); open = [:]; lock.unlock()
        all.forEach { $0.conn.cancel() }
    }

    /// Lets go of every request without deciding.
    public func releaseAll() {
        lock.lock(); let ids = Array(open.keys); lock.unlock()
        ids.forEach(release)
    }

    /// The request still waiting in a session, newest first. Nil once it was answered anywhere.
    public func ask(for sessionId: String) -> Ask? {
        lock.lock(); defer { lock.unlock() }
        return open.values.map(\.ask).filter { $0.sessionId == sessionId }.max { $0.at < $1.at }
    }

    /// Every request still waiting.
    public func all() -> [Ask] {
        lock.lock(); defer { lock.unlock() }
        return open.values.map(\.ask)
    }

    /// Lets go of one request without deciding (public: the app does this for a session it does not list).
    public func letGo(_ id: String) { release(id) }

    /// Whether a click here can answer this tool's prompt. A question dialog and the plan approval need the user's
    /// own words or choice sent with the answer (docs: "need updatedInput"), so they stay in the terminal.
    public static func answerable(_ toolName: String) -> Bool {
        !["AskUserQuestion", "ExitPlanMode"].contains(toolName)
    }

    /// Answers one request. False when it is no longer waiting (answered in the terminal, or the session moved on):
    /// nothing is decided then.
    @discardableResult
    public func decide(_ id: String, allow: Bool) -> Bool { settle(id, Self.decision(allow: allow)) }

    /// Hands a request the answer it is waiting for, whatever kind it is.
    @discardableResult
    public func settle(_ id: String, _ answer: Data) -> Bool {
        lock.lock(); let o = open.removeValue(forKey: id); lock.unlock()
        guard let o else { return false }
        Self.send(o.conn, answer)
        onChange?()
        return true
    }

    /// What the hook prints for Claude Code. A deny stops the turn, as "No" in the terminal does: Claude then waits
    /// for the user instead of trying another way round the step that was refused.
    public static func decision(allow: Bool) -> Data {
        var d: [String: Any] = ["behavior": allow ? "allow" : "deny"]
        if !allow {
            d["message"] = "The user denied this from ClockOffice."
            d["interrupt"] = true
        }
        let o: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": d]]
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
    }

    private static func answer(_ d: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": d]], options: [.sortedKeys])) ?? Data()
    }
    /// A plan approved, as it stands. (Claude Code wants its words back with a yes: "need updatedInput". Measured on
    /// 2.1.346, 2026-12-14: "User has approved your plan", and the session asks for permissions as usual after it.)
    public static func approval(_ input: Data) -> Data? {
        (try? JSONSerialization.jsonObject(with: input) as? [String: Any]).map { answer(["behavior": "allow", "updatedInput": $0]) }
    }
    /// A plan sent back with what should change. The session stays in planning and presents it again.
    public static func feedback(_ words: String) -> Data {
        answer(["behavior": "deny", "message": "The user has not approved this plan yet. They answered from their phone, through ClockOffice: \"\(words)\". Change the plan accordingly and present it again."])
    }
    /// The answers to a question dialog, by the question's own words. Nil when they do not fit the questions asked.
    public static func answers(_ input: Data, picks: [[Int]], words: [String]) -> Data? {
        guard var o = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any], let asked = o["questions"] as? [[String: Any]],
              !asked.isEmpty, picks.count == asked.count, words.count == asked.count else { return nil }
        var said: [String: String] = [:]
        for (i, q) in asked.enumerated() {
            guard let text = q["question"] as? String, said[text] == nil else { return nil }
            let labels = (q["options"] as? [[String: Any]] ?? []).map { $0["label"] as? String ?? "" }, many = q["multiSelect"] as? Bool == true
            let chosen = Set(picks[i]).sorted()
            guard chosen.allSatisfy({ labels.indices.contains($0) }) else { return nil }
            let all = chosen.map { labels[$0] } + (words[i].isEmpty ? [] : [words[i]])
            guard !all.isEmpty, many || all.count == 1 else { return nil }
            said[text] = all.joined(separator: ", ")
        }
        o["answers"] = said
        return answer(["behavior": "allow", "updatedInput": o])
    }

    private static func send(_ conn: NWConnection, _ body: Data) {
        var reply = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        reply.append(body)
        conn.send(content: reply, completion: .contentProcessed { _ in conn.cancel() })
    }
}

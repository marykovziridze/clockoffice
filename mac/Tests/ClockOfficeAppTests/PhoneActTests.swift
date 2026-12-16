import Foundation
import Testing
@testable import ClockOffice
@testable import ClockOfficeCore

/// The phone's answers go by the rules of the windows.
@MainActor private func ask(_ store: Store, _ what: PhoneAct) async -> String? {
    await withCheckedContinuation { c in store.fromPhone(what) { c.resume(returning: $0) } }
}
private func session(_ state: SessionState, certain: Bool = false, options: [String] = []) -> Session {
    var s = Session(id: "a", tool: "Claude Code", pid: 0, cwd: "/x", project: "P", title: "T", state: state, since: Date(timeIntervalSince1970: 9),
                    certain: certain, question: "Go on?", options: options.map { ReplyOption(label: $0, send: $0) })
    s.revision = "r1"
    return s
}

@MainActor @Test func anAnswerFromThePhoneGoesOnlyToTheQuestionTheUserSaw() async {
    let s = session(.asking, options: ["yes", "no"]), mark = Snapshot.mark(s.stamp)
    let store = Store(fixture: [s], replyable: ["a"])
    #expect(await ask(store, .reply(session: "a", mark: "old", asking: true, text: "yes"))?.contains("moved on") == true)
    #expect(await ask(store, .reply(session: "a", mark: mark, asking: false, text: "yes"))?.contains("moved on") == true)
    #expect(await ask(store, .option(session: "a", mark: "old", n: 0)) != nil)
    #expect(await ask(store, .option(session: "a", mark: mark, n: 2)) != nil)
    #expect(await ask(store, .reply(session: "b", mark: mark, asking: true, text: "yes"))?.contains("ended") == true)
    for bad in ["", "/clear", "!rm -rf x", "  #note", "@file", "x\\"] { #expect(await ask(store, .reply(session: "a", mark: mark, asking: true, text: bad)) != nil, "\(bad)") }
    #expect(await ask(store, .decide(session: "a", ask: "none", allow: true)) != nil)
    #expect(store.sentText(s) == nil)
    #expect(await ask(store, .option(session: "a", mark: mark, n: 1)) == nil)
    #expect(store.sentText(s) == "no")
    // A second press is not a second answer.
    #expect(await ask(store, .option(session: "a", mark: mark, n: 0))?.contains("already") == true)
}

@MainActor @Test func aWorkingSessionTakesAMessageAndOneThatCannotBeTypedIntoSaysWhy() async {
    let store = Store(fixture: [session(.working)], replyable: ["a"])
    #expect(await ask(store, .reply(session: "a", mark: "anything", asking: false, text: "also the footer\nplease")) == nil)
    let shut = Store(fixture: [session(.asking)], replyable: [])
    #expect(shut.phoneChoice(session(.asking)).why != nil)
    #expect(await ask(shut, .reply(session: "a", mark: Snapshot.mark(session(.asking).stamp), asking: true, text: "yes")) != nil)
    // A dialog takes one of its own answers, no typed words.
    let dialog = session(.asking, certain: true, options: ["One", "Two"])
    let open = Store(fixture: [dialog], replyable: ["a"])
    #expect(open.phoneChoice(dialog) == PhoneChoice())
    #expect(await ask(open, .reply(session: "a", mark: Snapshot.mark(dialog.stamp), asking: true, text: "yes")) != nil)
}

private final class OneSession: SessionSource, @unchecked Sendable {
    let tool = "Claude Code"
    private let lock = NSLock(); private var s: Session
    init(_ s: Session) { self.s = s }
    func set(_ change: (inout Session) -> Void) { lock.withLock { change(&s) } }
    func sessions() -> [Session] { lock.withLock { [s] } }
    func conversation(for s: Session, limit: Int) -> [Turn] { [] }
}

/// A dialog held by the hook, answered from the phone, down to what Claude Code reads back.
@MainActor private func held(_ tool: String, _ waits: String, _ input: String, _ run: (Store, OneSession, String) async throws -> Void) async throws -> [String: Any]? {
    var s = Session(id: "live", tool: "Claude Code", pid: 1, cwd: "/x", project: "P", title: "T", state: .asking, since: Date(), certain: true, waitingFor: waits)
    s.revision = "r"
    let source = OneSession(s), server = SnapshotServer(), port = try await server.startOnFreePort()
    defer { server.stop() }
    let store = Store(sources: [source], server: server)
    let body = #"{"session_id":"live","hook_event_name":"PermissionRequest","tool_name":"\#(tool)","tool_input":\#(input)}"#
    let hook = Task.detached { Shell.run("/usr/bin/curl", ["-s", "-f", "-m", "20", "-H", "x-clockoffice: hook", "--data-binary", "@-", "http://127.0.0.1:\(port)/permission"], stdin: body, timeout: 25).stdout }
    for _ in 0..<100 where server.permissions.ask(for: "live") == nil { try await Task.sleep(nanoseconds: 30_000_000) }
    store.refresh()
    for _ in 0..<100 where store.session("live") == nil { try await Task.sleep(nanoseconds: 30_000_000) }
    try await run(store, source, try #require(server.permissions.ask(for: "live")).id)
    server.permissions.releaseAll()
    let o = (try? JSONSerialization.jsonObject(with: Data(await hook.value.utf8))) as? [String: Any]
    return (o?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
}
private let twoQuestions = #"{"questions":[{"question":"Which colour?","multiSelect":false,"options":[{"label":"Red"},{"label":"Blue","description":"calm"}]},{"question":"Which fruits?","multiSelect":true,"options":[{"label":"Apple"},{"label":"Pear"},{"label":"Plum"}]}]}"#

@MainActor @Test func everyPartOfAQuestionDialogIsAnsweredFromThePhone() async throws {
    let d = try await held("AskUserQuestion", "input needed", twoQuestions) { store, _, id in
        let choice = store.phoneChoice(store.session("live")!)
        #expect(choice.ask?.kind == .questions); #expect(choice.ask?.questions?.map(\.many) == [false, true]); #expect(choice.ask?.whole == true)
        for (picks, words) in [([[0], []], ["", ""]), ([[0, 1], [0]], ["", ""]), ([[5], [0]], ["", ""]), ([[0]], [""]), ([[0], [0]], ["Green", ""]), ([[-1], [0]], ["", ""])] as [([[Int]], [String])] {
            #expect(await ask(store, .answers(session: "live", ask: id, picks: picks, words: words)) != nil, "\(picks) \(words)")
        }
        #expect(await ask(store, .answers(session: "live", ask: "another", picks: [[0], [0]], words: ["", ""])) != nil)
        #expect(await ask(store, .decide(session: "live", ask: id, allow: true)) != nil)
        #expect(await ask(store, .answers(session: "live", ask: id, picks: [[], [2, 0]], words: ["Green", "Fig"])) == nil)
    }
    let decision = try #require(d)
    #expect(decision["behavior"] as? String == "allow")
    let input = try #require(decision["updatedInput"] as? [String: Any])
    #expect(input["answers"] as? [String: String] == ["Which colour?": "Green", "Which fruits?": "Apple, Plum, Fig"])
    #expect((input["questions"] as? [Any])?.count == 2)
}

@MainActor @Test func aPlanIsApprovedOrSentBackFromThePhone() async throws {
    let plan = #"{"plan":"1. Write the file","planFilePath":"/x/plan.md"}"#
    let yes = try await held("ExitPlanMode", "permission prompt", plan) { store, _, id in
        let shown = store.phoneChoice(store.session("live")!).ask
        #expect(shown?.kind == .plan); #expect(shown?.plan == "1. Write the file")
        #expect(await ask(store, .decide(session: "live", ask: id, allow: true)) == nil)
    }
    #expect(yes?["behavior"] as? String == "allow"); #expect((yes?["updatedInput"] as? [String: String])?["plan"] == "1. Write the file")
    let back = try await held("ExitPlanMode", "permission prompt", plan) { store, _, id in
        #expect(await ask(store, .feedback(session: "live", ask: id, text: " ")) != nil)
        #expect(await ask(store, .feedback(session: "live", ask: id, text: "also the footer")) == nil)
    }
    #expect(back?["behavior"] as? String == "deny"); #expect((back?["message"] as? String)?.contains("also the footer") == true); #expect(back?["interrupt"] == nil)
}

@MainActor @Test func aDialogAnsweredInItsOwnWindowTakesNothingFromThePhone() async throws {
    let d = try await held("AskUserQuestion", "input needed", twoQuestions) { store, source, id in
        source.set { $0.state = .working; $0.certain = false; $0.waitingFor = nil; $0.revision = "r2" }
        #expect(await ask(store, .answers(session: "live", ask: id, picks: [[0], [0]], words: ["", ""])) != nil)
    }
    #expect(d == nil)
}

@MainActor @Test func aQuestionThatIsNotHeldShowsItsAnswersToRead() async {
    var s = session(.asking, certain: true); s.waitingFor = "input needed"; s.dialog = Data(twoQuestions.utf8)
    let store = Store(fixture: [s], replyable: [])
    let c = store.phoneChoice(s)
    #expect(c.ask?.questions?.map { $0.options.count } == [2, 3]); #expect(c.ask?.whole == false); #expect(c.why?.contains("on your Mac") == true)
    #expect(await ask(store, .answers(session: "a", ask: "", picks: [[0], [0]], words: ["", ""])) != nil)
    // An old request never stands in for the prompt of now.
    #expect(!Store.isFor(.init(id: "x", sessionId: "a", toolName: "Bash", agentId: nil, at: s.since.addingTimeInterval(-60), input: Data()), s))
    #expect(Store.isFor(.init(id: "x", sessionId: "a", toolName: "Bash", agentId: nil, at: s.since.addingTimeInterval(-3), input: Data()), s))
}

@MainActor @Test func aPictureGoesAlongWithWordsOrWithoutThem() async {
    let s = session(.asking), mark = Snapshot.mark(s.stamp), path = "/Users/x/Library/Application Support/ClockOffice/attachments/phone/Phone-1.png"
    let alone = Store(fixture: [s], replyable: ["a"])
    #expect(await ask(alone, .reply(session: "a", mark: mark, asking: true, text: "", files: [path])) == nil)
    #expect(alone.sentText(s) == "See (file: \"\(path)\")")
    let both = Store(fixture: [s], replyable: ["a"])
    #expect(await ask(both, .reply(session: "a", mark: mark, asking: true, text: "like this", files: [path, path])) == nil)
    #expect(both.sentText(s)?.hasPrefix("like this (files: ") == true)
    #expect(await ask(Store(fixture: [s], replyable: ["a"]), .reply(session: "a", mark: mark, asking: true, text: "/clear", files: [path])) != nil)
    #expect(await ask(Store(fixture: [s], replyable: ["a"]), .reply(session: "a", mark: mark, asking: true, text: "", files: [])) != nil)
}

private let script = "cat > notes.md <<'EOF'\n# Title\n  - one\nEOF\ngit status"

/// Several requests of one session, held by the hook, each with what Claude Code would read back for it.
@MainActor private func several(_ asks: [(agent: String?, command: String, ago: Int)], busy: Bool = false, phone: Bool = false, _ run: (Store, SnapshotServer) async throws -> Void) async throws -> [String?] {
    var s = Session(id: "live", tool: "Claude Code", pid: 1, cwd: "/x", project: "P", title: "T", state: .asking, since: Date(), certain: true, waitingFor: "permission prompt")
    s.revision = "r"
    if busy { s.state = .working; s.certain = false; s.waitingFor = nil }
    let server = SnapshotServer(), port = try await server.startOnFreePort()
    defer { server.stop() }
    let store = Store(sources: [OneSession(s)], server: server)
    store.phoneAsks = { phone }
    var hooks: [Task<String, Never>] = []
    for (i, a) in asks.enumerated() {
        var o: [String: Any] = ["session_id": "live", "hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": ["command": a.command]]
        o["agent_id"] = a.agent
        let body = String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self), since = Int(Date().timeIntervalSince1970) - a.ago
        hooks.append(Task.detached { Shell.run("/usr/bin/curl", ["-s", "-f", "-m", "20", "-H", "x-clockoffice: hook", "-H", "x-clockoffice-since: \(since)", "--data-binary", "@-", "http://127.0.0.1:\(port)/permission"], stdin: body, timeout: 25).stdout })
        for _ in 0..<100 where server.permissions.all().count <= i { try await Task.sleep(nanoseconds: 30_000_000) }
    }
    store.refresh()
    for _ in 0..<100 where store.session("live") == nil { try await Task.sleep(nanoseconds: 30_000_000) }
    try await run(store, server)
    server.permissions.releaseAll()
    var out: [String?] = []
    for h in hooks {
        let o = (try? JSONSerialization.jsonObject(with: Data(await h.value.utf8))) as? [String: Any]
        out.append(((o?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])?["behavior"] as? String)
    }
    return out
}

@MainActor @Test func requestsSideBySideAreAnsweredOneByOneEachWithItsOwnWords() async throws {
    let said = try await several([(nil, script, 2), ("helper", "npm test", 1)]) { store, _ in
        let first = try #require(store.phoneChoice(store.session("live")!).ask)
        #expect(first.parts.first?.text == script); #expect(first.more == 1); #expect(first.whole)
        #expect(await ask(store, .decide(session: "live", ask: first.id, allow: true)) == nil)
        // It goes on asking, now with the other one, and the first can't be answered again.
        let second = try #require(store.phoneChoice(store.session("live")!).ask)
        #expect(second.parts.first?.text == "npm test"); #expect(second.more == nil)
        #expect(await ask(store, .decide(session: "live", ask: first.id, allow: true)) != nil)
        #expect(await ask(store, .decide(session: "live", ask: second.id, allow: false)) == nil)
        #expect(store.sentText(store.session("live")!) == "Deny")
    }
    #expect(said == ["allow", "deny"])
}

@MainActor @Test func aRequestThatStoodInLineCanStillBeAnswered() async throws {
    let said = try await several([("helper", "npm test", 300)]) { store, _ in
        let a = try #require(store.phoneChoice(store.session("live")!).ask)
        #expect(await ask(store, .decide(session: "live", ask: a.id, allow: true)) == nil)
    }
    #expect(said == ["allow"])
}

@MainActor @Test func aRequestThatIsNotHeldIsReadAsItStandsAndSaysWhy() async throws {
    var s = session(.asking, certain: true); s.waitingFor = "permission prompt"
    s.step = try JSONSerialization.data(withJSONObject: ["command": script]); s.stepTool = "Bash"
    let store = Store(fixture: [s], replyable: []), c = store.phoneChoice(s)
    #expect(c.ask?.parts.first?.text == script); #expect(c.ask?.tool == "Bash"); #expect(c.ask?.id == ""); #expect(c.ask?.whole == false)
    #expect(c.why?.contains("on your Mac") == true)
    #expect(await ask(store, .decide(session: "a", ask: "", allow: true)) != nil)
    #expect(await ask(store, .decide(session: "a", ask: "", allow: false)) != nil)
}

@MainActor @Test func aHelpersRequestIsAnsweredWhileItsSessionSaysItIsBusy() async throws {
    let said = try await several([("one", script, 0), ("two", "npm test", 0)], busy: true, phone: true) { store, _ in
        let s = try #require(store.session("live"))
        #expect(s.state == .asking); #expect(store.canDecide(s))
        let first = try #require(store.phoneChoice(s).ask)
        #expect(first.parts.first?.text == script); #expect(first.more == 1)
        #expect(await ask(store, .decide(session: "live", ask: first.id, allow: true)) == nil)
        for _ in 0..<100 where store.session("live")?.question?.contains("npm test") != true { try await Task.sleep(nanoseconds: 30_000_000) }
        let second = try #require(store.phoneChoice(store.session("live")!).ask)
        #expect(second.parts.first?.text == "npm test")
        #expect(await ask(store, .decide(session: "live", ask: second.id, allow: false)) == nil)
        for _ in 0..<100 where store.session("live")?.state != .working { try await Task.sleep(nanoseconds: 30_000_000) }
        #expect(store.session("live")?.state == .working)
    }
    #expect(said == ["allow", "deny"])
}

@MainActor @Test func atTheMacAHelpersRequestGoesToItsOwnWindow() async throws {
    _ = try await several([("one", "npm test", 0)], busy: true, phone: false) { store, _ in
        #expect(store.session("live")?.state == .working); #expect(store.phoneChoice(store.session("live")!).ask == nil)
    }
    // Nor does the main agent's own request, answered in the window while the hook hangs on, come back as a question.
    _ = try await several([(nil, "npm test", 0)], busy: true, phone: true) { store, _ in #expect(store.session("live")?.state == .working) }
}

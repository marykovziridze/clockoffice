import Foundation

/// What the phone can do to a session, and what it is told it can do. The app carries it out with the very checks its
/// own windows use (`Store`); this file only says what was asked and what is shown.
public enum PhoneAct: Equatable, Sendable {
    /// Words for a session. `mark` is the question as it stood when the user began typing, `asking` whether it was one.
    /// `files`: what goes along, by its place on this Mac.
    case reply(session: String, mark: String, asking: Bool, text: String, files: [String] = [])
    /// One of a question's answers, by its place.
    case option(session: String, mark: String, n: Int)
    /// Answers to every question of a dialog: the places of the chosen ones, and the user's own words beside them.
    case answers(session: String, ask: String, picks: [[Int]], words: [String])
    /// What should change in a plan.
    case feedback(session: String, ask: String, text: String)
    /// Allow or Deny for exactly this request (for a plan: approve it, or leave it and stop).
    case decide(session: String, ask: String, allow: Bool)
    /// Ask the session to quit. Its conversation is kept.
    case stop(session: String)
}

/// What the phone may do with one session.
public struct PhoneChoice: Equatable, Sendable {
    public var canType: Bool
    /// Why there is nothing to press, in plain words; nil when there is.
    public var why: String?
    public var ask: PhoneAsk?
    /// The session's page in the Claude app, where the phone can type when it cannot here (Remote Control is on).
    public var link: String?
    /// Whether it can be asked to quit.
    public var canStop = false
    public init(canType: Bool = false, why: String? = nil, ask: PhoneAsk? = nil, link: String? = nil) {
        self.canType = canType; self.why = why; self.ask = ask; self.link = link
    }
}

/// A permission request, written out in full for the phone. Allow is offered only when every word of it is there.
public struct PhoneAsk: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable { public var name: String, text: String }
    public struct Question: Codable, Equatable, Sendable { public var text: String, many: Bool, options: [Part] }
    public enum Kind: String, Codable, Sendable { case permission, plan, questions }
    public var kind: Kind = .permission
    /// The plan's own words, or the dialog's questions, when it is one of those.
    public var plan: String?
    public var questions: [Question]?
    public var id: String, tool: String
    public var parts: [Part]
    /// False when something is cut or masked: then it can be denied from the phone, not allowed.
    public var whole: Bool
    /// How many more requests of the same session wait behind this one.
    public var more: Int?

    /// How much is shown: a command or an edit, and a plan or a dialog, which are read like a text.
    static let limit = 20_000, textLimit = 60_000

    public init(_ ask: PermissionDesk.Ask, folder: String) {
        id = ask.id; tool = Self.plain(ask.toolName)
        let input = (try? JSONSerialization.jsonObject(with: ask.input)) as? [String: Any]
        let first = ["command", "file_path", "url"]
        if ask.toolName == "AskUserQuestion" {
            kind = .questions
            let asked = (input?["questions"] as? [[String: Any]] ?? []).map { q in
                Question(text: Self.plain(Redactor.redact(q["question"] as? String ?? "")), many: q["multiSelect"] as? Bool == true,
                         options: (q["options"] as? [[String: Any]] ?? []).map {
                             Part(name: Self.plain(Redactor.redact($0["label"] as? String ?? "")), text: Self.plain(Redactor.redact($0["description"] as? String ?? "")))
                         })
            }
            questions = asked; parts = []
            whole = !asked.isEmpty && asked.reduce(0) { $0 + $1.text.count + $1.options.reduce(0) { $0 + $1.name.count + $1.text.count } } <= Self.textLimit
            return
        }
        let names = first.filter { input?[$0] != nil } + (input ?? [:]).keys.filter { !first.contains($0) }.sorted()
        var room = ask.toolName == "ExitPlanMode" ? Self.textLimit : Self.limit, all = input != nil
        parts = names.compactMap { name in
            let value = input![name]!
            let raw = value as? String ?? (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .prettyPrinted, .withoutEscapingSlashes]))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
            let masked = Redactor.redact(raw)
            if masked != raw { all = false }
            guard room > 0 else { all = false; return nil }
            if masked.count > room { all = false }
            let text = Self.plain(String(masked.prefix(room)))
            room -= masked.count
            return Part(name: Self.plain(name), text: text)
        }
        if ask.toolName == "ExitPlanMode" {
            kind = .plan
            plan = parts.first { $0.name == "plan" }?.text ?? ""
            if plan?.isEmpty != false { all = false }
            parts.removeAll { $0.name == "plan" || $0.name == "planFilePath" }
        }
        parts.append(Part(name: "folder", text: Self.plain(folder)))
        whole = all
    }

    /// A dialog or a request this app does not hold: to read, not to answer. It has no id.
    public init(toRead dialog: Data, tool: String = "AskUserQuestion", session: String, folder: String) {
        self.init(.init(id: "", sessionId: session, toolName: tool, agentId: nil, at: Date(), input: dialog), folder: folder)
        whole = false
    }

    /// Characters nobody sees can make a command read as another one (reversed text, invisible marks): they are named.
    static func plain(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            switch c.properties.generalCategory {
            case .control where c != "\n" && c != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                out.append(contentsOf: "⟨U+\(String(c.value, radix: 16, uppercase: true))⟩".unicodeScalars)
            default: out.append(c)
            }
        }
        return String(out)
    }
}

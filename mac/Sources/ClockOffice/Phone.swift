import AppKit
import Observation
import ClockOfficeCore
import ClockOfficeUI

/// The phone page's switch on this Mac: the door, its passcode, its certificate, and its address inside the user's
/// Tailscale network. Off until the user turns it on; off again closes the address and ends any unlock.
@MainActor
final class Phone {
    enum State: Equatable { case off, starting, on(host: String), failed(String) }
    private(set) var state: State = .off {
        didSet { if case .on = state { awake.wanted = true } else { awake.wanted = false } }
    }
    /// The Mac stays awake for the phone, on the charger only.
    let awake = KeepAwake()
    let gate: PhoneGate
    let cert: PhoneCert
    let push: PhonePush
    private var due = PhoneNudge()
    /// The questions the page could show since `at`.
    private var shown: (keys: [String], at: Date) = ([], .distantPast)
    private let door: PhoneDoor
    private let port: UInt16
    /// Where earlier versions listened, for Tailscale to pass on.
    private let oldPort: UInt16
    private let work = DispatchQueue(label: "clockoffice.phone", qos: .userInitiated)
    private static let pause: TimeInterval = 20
    /// Counts the switches, so a slow start that was switched off meanwhile does not come on after all.
    private var turn = 0

    var wanted: Bool {
        get { UserDefaults.standard.bool(forKey: "phonePage") }
        set { UserDefaults.standard.set(newValue, forKey: "phonePage") }
    }

    /// Whether the phone may answer, not only look.
    var answering: Bool {
        get { UserDefaults.standard.bool(forKey: "phoneAnswers") }
        set { UserDefaults.standard.set(newValue, forKey: "phoneAnswers") }
    }
    /// An earlier version handed a plain http address to Tailscale, and it is not yet taken back for certain.
    private var shared: Bool {
        get { UserDefaults.standard.bool(forKey: "phoneShared") }
        set { UserDefaults.standard.set(newValue, forKey: "phoneShared") }
    }

    init(directory: URL, sources: [SessionSource]) {
        gate = PhoneGate(file: directory.appendingPathComponent("phone-passcode.json"))
        cert = PhoneCert(folder: directory.appendingPathComponent("phone-certificate"))
        push = PhonePush(file: directory.appendingPathComponent("phone-push.json"))
        oldPort = Edition.current.port + 1
        port = Edition.current.port + 2
        door = PhoneDoor(gate: gate, icon: Self.icon()) { s, limit in
            sources.first { $0.tool == s.tool }?.conversation(for: s, limit: limit) ?? []
        }
        door.push = push
        let files = PhoneFiles(folder: directory.appendingPathComponent("attachments/phone"))
        door.files = files
        work.async { files.tidy() }
        door.onLost = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.wanted { self.start(again: true) } } }
        }
        let log = directory.appendingPathComponent("phone.log"), queue = DispatchQueue(label: "clockoffice.phone-log")
        door.onEvent = { what in
            let line = "\(ISO8601DateFormatter().string(from: Date())) \(what)\n"
            queue.async {
                if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                guard let fh = try? FileHandle(forWritingTo: log) else { return }
                defer { try? fh.close() }
                _ = try? fh.seekToEnd()
                try? fh.write(contentsOf: Data(line.utf8))
            }
        }
    }

    func update(_ sessions: [Session], choices: [String: PhoneChoice], limited: Bool, usage: PhoneDoor.Usage) {
        door.update(sessions, choices: choices, answering: answering, limited: limited, usage: usage)
    }
    func onAct(_ run: @escaping @MainActor (PhoneAct, @escaping @Sendable (String?) -> Void) -> Void) {
        let note = door.onEvent
        door.act = { what, told in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    run(what) { problem in
                        note?("\(Self.words(what)) -> \(problem ?? "done")")
                        told(problem)
                    }
                }
            }
        }
    }
    /// One line for the record: what the phone asked for. A secret in it is masked, as everywhere.
    nonisolated private static func words(_ what: PhoneAct) -> String {
        switch what {
        case let .reply(s, _, _, text, files): return "reply \(s) \(files.isEmpty ? "" : "[\(files.count) file\(files.count == 1 ? "" : "s")] ")\(Words.clip(Redactor.redact(text), 500))"
        case let .option(s, _, n): return "answer \(s) choice \(n + 1)"
        case let .answers(s, _, picks, words): return "answers \(s) choices \(picks) \(Words.clip(Redactor.redact(words.joined(separator: " | ")), 500))"
        case let .feedback(s, _, text): return "plan feedback \(s) \(Words.clip(Redactor.redact(text), 500))"
        case let .decide(s, ask, allow): return "\(allow ? "allow" : "deny") \(s) request \(ask)"
        }
    }

    /// Told when the state changes after `start`, with what went wrong or nil.
    /// While the page is wanted but does not come on (after a restart of the Mac, ClockOffice is often up before
    /// Tailscale), it is tried again every `pause` seconds without the user doing anything.
    func start(again: Bool = false, _ told: @escaping @MainActor (String?) -> Void = { _ in }) {
        guard gate.isSet else { return }
        turn += 1
        let mine = turn, door = door, port = port, cert = cert
        if !again { state = .starting }
        takeBack()
        work.async {
            let result: Result<String, Error> = Result {
                let me = try Tailnet.me()
                if cert.host == nil { try cert.make(host: me.host) }
                guard cert.host == me.host else { throw Tailnet.Problem("This Mac has another Tailscale name now, so the page needs a new certificate. Choose “Make a new certificate” in the Phone page menu.") }
                if let ends = cert.ends, ends < Date() { throw Tailnet.Problem("The page's certificate has run out. Choose “Make a new certificate” in the Phone page menu.") }
                try door.start(me: me, port: port, identity: try cert.identity(), pages: true)
                return "\(me.host):\(port)"
            }
            DispatchQueue.main.async {
                guard mine == self.turn else { return }
                switch result {
                case .success(let host): self.state = .on(host: host); told(nil)
                case .failure(let e):
                    self.state = .failed(e.localizedDescription); told(e.localizedDescription)
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.pause) { [weak self] in
                        // Not when it was switched off, or tried by hand, meanwhile.
                        guard let self, self.wanted, self.turn == mine else { return }
                        self.start(again: true)
                    }
                }
            }
        }
    }

    /// Closes the page and its address at once, and ends any unlock.
    func stop() {
        guard state != .off else { return }
        turn += 1
        state = .off
        let door = door
        door.stop()
        work.async { door.stop() } // behind a start still running
    }

    /// Before this Mac sleeps or the app ends: the page on the phone says which, instead of guessing. Waits the moment the
    /// words need to leave; macOS gives an app that long.
    func part(_ why: String) {
        guard case .on = state, door.part(why) else { return }
        Thread.sleep(forTimeInterval: 0.3)
    }
    /// Seconds since this Mac was touched.
    static var idle: TimeInterval { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
    /// The page is on and may answer.
    var canAnswer: Bool { if case .on = state { return answering } else { return false } }
    func lookedAt(within s: TimeInterval) -> Bool { Date().timeIntervalSince(door.lastLook) < s }

    /// Nudges the phone when a session asks and the user is away from this Mac.
    func tell(_ asking: [Session]) {
        let now = Date(), all = asking.map { (key: "\($0.id)@\(Int($0.since.timeIntervalSince1970))", since: $0.since) }, look = door.lastLook
        // Asked for after they were there: the user has had these in front of them.
        if look > shown.at { due.saw(shown.keys) }
        shown = (all.map(\.key), now)
        guard case .on = state, push.isOn else { return }
        let idle = Self.idle
        // Somebody is looking at the page right now: it asks every four seconds. Looked at before anything counts as told:
        // a question of the five minutes after an unlock, the phone back in the pocket, never came through.
        guard now.timeIntervalSince(look) > 10, due.due(all, idle: idle, now: now) else { return }
        nudge { _ in }
    }
    /// `told`: what went wrong, or nil.
    func nudge(_ told: @escaping @MainActor (String?) -> Void) {
        let push = push, note = door.onEvent
        Task {
            let r = await push.nudge()
            note?("nudged \(r)")
            let fine = r.contains { (200..<300).contains($0) }
            told(fine ? nil : r.isEmpty ? "No phone has notifications on." : r.contains(0) ? "Apple's notification service could not be reached." : "Apple's notification service refused it (\(r.map(String.init).joined(separator: ", "))).")
        }
    }

    /// Opens the setup page for as long as its window is up. `visited`: the phone opened the real page after it.
    func setUp(visited: @escaping @MainActor () -> Void, _ told: @escaping @MainActor (Result<PhoneSetup, Error>) -> Void) {
        guard case .on(let host) = state else { return }
        let cert = cert, door = door, port = port + 1
        work.async {
            let r: Result<PhoneSetup, Error> = Result {
                let me = try Tailnet.me()
                door.onVisit = { from in if from != me.address { DispatchQueue.main.async { MainActor.assumeIsolated(visited) } } }
                return try PhoneSetup(cert: cert, me: me, open: "https://\(host)/", port: port) { door.isMine($0) }
            }
            DispatchQueue.main.async { told(r) }
        }
    }

    /// Makes a new certificate; the phone needs the new profile after it.
    func renew(_ told: @escaping @MainActor (String?) -> Void) {
        let cert = cert
        stop()
        work.async {
            let problem: String? = { do { try cert.make(host: Tailnet.me().host); return nil } catch { return error.localizedDescription } }()
            DispatchQueue.main.async { if let problem { self.start(); told(problem) } else { self.start(told) } }
        }
    }

    /// Takes away the plain http address of earlier versions, and keeps trying until it is gone.
    func takeBack() {
        guard shared else { return }
        let port = oldPort
        work.async {
            let gone = (try? Tailnet.withdraw(port: port)) != nil
            DispatchQueue.main.async {
                if gone { self.shared = false } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.pause) { [weak self] in self?.takeBack() }
                }
            }
        }
    }

    /// The app's icon for the phone's home screen: 180 pixels, on a filled ground (the phone rounds the corners).
    private static func icon() -> Data? {
        let art = Assets.url("icon-clock.png").flatMap(NSImage.init(contentsOf:)), standard = art != nil
        guard let image = art ?? NSApp?.applicationIconImage,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 180, pixelsHigh: 180, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // The artwork is a rounded tile with room around it, as macOS wants; the phone cuts its own corners. So the
        // ground is the tile's colour, and the tile is drawn large enough for its edge to fall outside.
        NSColor(srgbRed: 0.953, green: 0.957, blue: 0.941, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 180, height: 180).fill()
        let side: CGFloat = standard ? 240 : 180
        image.draw(in: NSRect(x: 90 - side / 2, y: 90 - side / 2, width: side, height: side))
        return rep.representation(using: .png, properties: [:])
    }
}

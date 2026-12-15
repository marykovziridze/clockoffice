import CryptoKit
import Foundation
import Network

/// The one-time setup of the phone, for as long as its window is open on this Mac: a QR code leads to a small plain
/// page that hands over the certificate's profile and says what to tap. It holds nothing from any session.
///
/// It has to be plain http: the phone does not know this Mac yet, that is what the profile is for. It is offered on the
/// Tailscale address only and to the user's own devices, so Tailscale vouches for the way there. Should the phone's
/// Tailscale be off on a network somebody else runs, that network could hand over a profile of its own; so the profile
/// carries a number in its name that is shown on this Mac only, and the user compares the two before installing.
/// An Android phone takes the bare certificate instead, which has no name to carry a number: there the user compares the
/// start of its fingerprint, which Android shows once it is installed.
public final class PhoneSetup: @unchecked Sendable {
    /// What the profile's name ends in on the phone.
    public let number: String
    /// The start of the certificate's SHA-256 fingerprint, as Android shows it ("AB:12:CD:34").
    public let fingerprint: String
    public let address: String
    private let page: String, android: String
    private let profile: Data, root: Data
    private let lock = NSLock()
    private var listener: NWListener?
    private var line: PhoneLine?
    private var expected: Set<UInt16> = []

    /// `open`: the address of the real page, for the last step.
    public init(cert: PhoneCert, me: Tailnet.Me, open: String, port: UInt16, admit: @escaping @Sendable (String) -> Bool) throws {
        guard let root = cert.root, let host = cert.host else { throw Tailnet.Problem("The phone page has no certificate yet.") }
        number = String(format: "%04d", Int.random(in: 0...9999))
        profile = try PhoneCert.profile(root: root, host: host, name: "ClockOffice \(number)")
        self.root = root
        fingerprint = Self.fingerprint(root)
        page = PhonePage.setup(open: open)
        android = PhonePage.setupAndroid(open: open)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let l = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .setup = $0 { return }; ready.signal() }
        address = "http://\(me.address):\(port)"
        l.newConnectionHandler = { [weak self] c in self?.accept(c) ?? c.cancel() }
        l.start(queue: .global(qos: .userInitiated))
        guard ready.wait(timeout: .now() + 5) == .success, case .ready = l.state, let inner = l.port?.rawValue else {
            l.cancel(); throw Tailnet.Problem("The setup page could not be opened on this Mac.")
        }
        listener = l
        line = try PhoneLine(address: me.address, port: port, door: inner, admit: admit, expect: { [weak self] p, _ in self?.lock.withLock { _ = self?.expected.insert(p) } })
    }
    deinit { stop() }

    public func stop() {
        let (l, w) = lock.withLock { () -> (NWListener?, PhoneLine?) in defer { listener = nil; line = nil }; return (listener, line) }
        w?.close(); l?.cancel()
    }

    static func fingerprint(_ der: Data) -> String { SHA256.hash(data: der).prefix(4).map { String(format: "%02X", $0) }.joined(separator: ":") }

    func answer(_ r: PhoneDoor.Request) -> PhoneDoor.Response {
        guard r.method == "GET" else { return .init(404) }
        switch r.path {
        case "/": return .init(200, "text/html; charset=utf-8", Data((r.headers["user-agent"]?.contains("Android") == true ? android : page).utf8))
        case "/ClockOffice.crt": return .init(200, "application/x-x509-ca-cert", root, headers: [("Content-Disposition", "attachment; filename=\"ClockOffice.crt\"")])
        case "/app.css": return .init(200, "text/css; charset=utf-8", Data((PhonePage.css + PhonePage.setupCss).utf8))
        case "/ClockOffice.mobileconfig": return .init(200, "application/x-apple-aspen-config", profile)
        default: return .init(404)
        }
    }

    private func accept(_ c: NWConnection) {
        guard case .hostPort(_, let from) = c.endpoint, lock.withLock({ expected.remove(from.rawValue) != nil }) else { c.cancel(); return }
        c.start(queue: .global(qos: .userInitiated))
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { c.cancel() }
        read(c, Data())
    }
    private func read(_ c: NWConnection, _ soFar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, done, error in
            guard let self, error == nil else { c.cancel(); return }
            let buf = soFar + (data ?? Data())
            let out: PhoneDoor.Response
            do {
                guard let r = try PhoneDoor.parse(buf) else { if done { c.cancel() } else { self.read(c, buf) }; return }
                out = self.answer(r)
            } catch { out = .init((error as? PhoneDoor.Refused)?.status ?? 400) }
            c.send(content: PhoneDoor.wire(out), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        }
    }
}

extension PhonePage {
    static let setupCss = #"""

    .setup { max-width:480px; margin:0 auto; padding:calc(env(safe-area-inset-top) + 28px) 24px calc(env(safe-area-inset-bottom) + 28px); }
    .setup h1 { font-size:28px; line-height:1.2; margin:0 0 8px; letter-spacing:-.01em; }
    .setup ol { list-style:none; margin:0; padding:0; counter-reset:n; }
    .setup li { counter-increment:n; padding:22px 0 22px 40px; position:relative; border-bottom:1px solid var(--hair); }
    .setup li:last-child { border:0; }
    .setup li::before { content:counter(n); position:absolute; left:0; font-weight:700; color:var(--accent); }
    .setup p { margin:0; } .setup p + p { margin-top:8px; } .setup .path { color:var(--sub); }
    /* What the phone's own Settings show, drawn plainly: to recognise, not to tap. */
    .setup .see { display:flex; align-items:center; justify-content:space-between; gap:12px; min-height:50px; margin:12px 0 16px; padding:0 16px; border-radius:25px;
      background:var(--fill); pointer-events:none; user-select:none; -webkit-user-select:none; }
    .setup .see:last-child { margin-bottom:0; }
    .setup .see b { display:inline-block; margin-left:2px; padding:0 8px; border-radius:6px; border:1.5px dashed var(--accent); color:var(--accent); font-weight:600; font-size:15px; }
    .setup .see i { width:9px; height:9px; border:solid var(--sub); border-width:2px 2px 0 0; transform:rotate(45deg); flex:none; }
    .setup .see em { font-style:normal; font-weight:600; font-size:15px; color:#fff; background:#0A7AFF; border-radius:16px; padding:5px 14px; }
    .setup .see u { width:48px; height:28px; border-radius:14px; background:#34C759; position:relative; flex:none; }
    .setup .see u::after { content:""; position:absolute; right:2px; top:2px; width:24px; height:24px; border-radius:50%; background:#fff; }
    .setup .go { display:block; margin-top:14px; min-height:50px; line-height:50px; border-radius:25px; text-align:center; font-weight:600; background:var(--ink); color:var(--panel); text-decoration:none; }
    .setup .go:active { opacity:.6; }
    """#

    static func setup(open: String) -> String { #"""
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <title>Set up ClockOffice</title>
    <link rel="stylesheet" href="/app.css">
    </head>
    <body>
    <main class="setup">
    <h1>Set up ClockOffice</h1>
    <ol>
    <li><p><strong>Get the file</strong></p><p>Tap Allow, then Close.</p><a class="go" href="/ClockOffice.mobileconfig">Get the file</a></li>
    <li><p><strong>Install it</strong></p>
    <p>Open the <strong>Settings</strong> app. Near the top, under your name, tap this new row:</p>
    <div class="see" role="img" aria-label="A row that says Profile Downloaded"><span>Profile Downloaded</span><i></i></div>
    <p>Is the number the same as on your Mac? Then tap Install, top right.</p>
    <div class="see" role="img" aria-label="ClockOffice with a number, and an Install button"><span>ClockOffice <b>number</b></span><em>Install</em></div>
    <p class="path">“Not Signed” in red is fine: you made it yourself. No such row? Look in General › VPN &amp; Device Management.</p></li>
    <li><p><strong>Trust it</strong></p>
    <p>Still in Settings: tap General, then About. Scroll to the very bottom and tap:</p>
    <div class="see" role="img" aria-label="A row that says Certificate Trust Settings"><span>Certificate Trust Settings</span><i></i></div>
    <p>Switch this on:</p>
    <div class="see" role="img" aria-label="ClockOffice on this Mac, switched on"><span>ClockOffice on this Mac</span><u></u></div></li>
    <li><p><strong>Put it on your Home Screen</strong></p>
    <p>Come back here and tap the button below. On the page that opens, tap Safari's menu, next to the address, then:</p>
    <div class="see" role="img" aria-label="Share"><span>Share</span></div>
    <div class="see" role="img" aria-label="Add to Home Screen"><span>Add to Home Screen</span></div>
    <p class="path">Not there? Tap View More first.</p><a class="go" href="\#(open)">Open ClockOffice</a></li>
    </ol>
    </main>
    </body>
    </html>
    """# }

    /// The same four steps on Android: the bare certificate, installed from Settings, then checked by its fingerprint.
    static func setupAndroid(open: String) -> String { #"""
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <title>Set up ClockOffice</title>
    <link rel="stylesheet" href="/app.css">
    </head>
    <body>
    <main class="setup">
    <h1>Set up ClockOffice</h1>
    <ol>
    <li><p><strong>Get the file</strong></p><p>Chrome says it can't download it securely: tap Keep. It lands in Downloads.</p><a class="go" href="/ClockOffice.crt">Get the file</a></li>
    <li><p><strong>Install it</strong></p>
    <p>Open <strong>Settings</strong> and search for:</p>
    <div class="see" role="img" aria-label="CA certificate"><span>CA certificate</span><i></i></div>
    <p>Tap Install anyway, then pick <strong>ClockOffice.crt</strong> from Downloads.</p>
    <p class="path">Not found? Security &amp; privacy › More security settings › Encryption &amp; credentials › Install a certificate › CA certificate.</p></li>
    <li><p><strong>Check it</strong></p>
    <p>Search Settings for <strong>Trusted credentials</strong>, open it, tap User, then:</p>
    <div class="see" role="img" aria-label="ClockOffice on this Mac"><span>ClockOffice on this Mac</span><i></i></div>
    <p>Its SHA-256 fingerprint must start with the one on your Mac. If not, tap Uninstall.</p></li>
    <li><p><strong>Put it on your Home screen</strong></p>
    <p>Tap the button below. On the page that opens, tap Chrome's menu ⋮, then:</p>
    <div class="see" role="img" aria-label="Add to Home screen"><span>Add to Home screen</span></div>
    <div class="see" role="img" aria-label="Install"><span>Install</span></div>
    <p class="path">The icon lands among your apps; hold it to put it on a Home screen page.</p><a class="go" href="\#(open)">Open ClockOffice</a></li>
    </ol>
    </main>
    </body>
    </html>
    """# }
}

import Foundation

/// The private way from the user's phone to this Mac: Tailscale, run through its own command.
/// The app offers the phone page itself, on this Mac's address in the user's own network, with a certificate of its own
/// (`PhoneCert`). Nothing here ever asks Tailscale for a certificate, which would put this Mac's name in a public
/// list, or for Funnel (Tailscale's way onto the public internet).
public enum Tailnet {
    public struct Me: Equatable, Sendable {
        /// This Mac's full name in the network, without the closing dot.
        public var host: String
        /// The login the phone must be signed in with: the one this Mac is signed in with.
        public var login: String
        /// This Mac's own address in the network: the only one the page is offered on.
        public var address: String
        public init(host: String, login: String, address: String = "127.0.0.1") { self.host = host; self.login = login; self.address = address }
    }

    public struct Problem: LocalizedError, Equatable {
        public var words: String
        public var errorDescription: String? { words }
        public init(_ words: String) { self.words = words }
    }

    static let http = 80

    public static func locate() -> String? {
        ["/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Who this Mac is in the network, from `tailscale status --json`.
    public static func me(_ status: Data) throws -> Me {
        guard let o = (try? JSONSerialization.jsonObject(with: status)) as? [String: Any] else {
            throw Problem("Tailscale did not answer. Open the Tailscale app and try again.")
        }
        guard o["BackendState"] as? String == "Running" else { throw Problem("Tailscale is off or signed out. Switch it on and try again.") }
        guard let me = o["Self"] as? [String: Any], let dns = me["DNSName"] as? String,
              let id = (me["UserID"] as? NSNumber)?.stringValue,
              let login = ((o["User"] as? [String: Any])?[id] as? [String: Any])?["LoginName"] as? String,
              !login.isEmpty, login != "tagged-devices" else {
            throw Problem("Tailscale does not say who this Mac belongs to, so the phone page stays off.")
        }
        let host = dns.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard host.contains(".") else { throw Problem("This Mac has no name in your Tailscale network. Switch on MagicDNS in Tailscale.") }
        guard let address = (me["TailscaleIPs"] as? [String])?.first(where: { $0.hasPrefix("100.") }) else {
            throw Problem("This Mac has no address in your Tailscale network yet.")
        }
        return Me(host: host, login: login, address: address)
    }

    /// What Tailscale already does with the address the page needs, from `tailscale serve status --json`.
    enum Share: Equatable { case free, ours, taken }
    static func share(_ status: Data, port: UInt16) -> Share {
        guard let o = (try? JSONSerialization.jsonObject(with: status)) as? [String: Any] else { return .taken }
        guard let entry = (o["TCP"] as? [String: Any])?[String(http)] as? [String: Any] else { return .free }
        guard entry["HTTP"] as? Bool == true else { return .taken }
        let sites = (o["Web"] as? [String: Any] ?? [:]).filter { $0.key.hasSuffix(":\(http)") }
        let targets = sites.values.flatMap { site -> [String] in
            ((site as? [String: Any])?["Handlers"] as? [String: Any] ?? [:]).map { path, h in
                path + " " + ((h as? [String: Any])?["Proxy"] as? String ?? "other")
            }
        }
        return targets == ["/ http://127.0.0.1:\(port)"] ? .ours : .taken
    }

    private static func run(_ args: [String], timeout: TimeInterval = 10) throws -> Shell.Result {
        guard let cli = locate() else { throw Problem("Tailscale is not installed on this Mac.") }
        return Shell.run(cli, args, timeout: timeout)
    }

    /// What Tailscale shares now. No answer is an error, never "nothing of ours": switching the page off said all was
    /// well while Tailscale could not be reached, and the address came back with it (security review, 2026-12-14).
    static func shared(_ r: Shell.Result) throws -> Data {
        let d = Data(r.stdout.utf8)
        guard r.status == 0, (try? JSONSerialization.jsonObject(with: d)) is [String: Any] else {
            throw Problem("Tailscale did not answer. Open the Tailscale app and try again.")
        }
        return d
    }

    public static func me() throws -> Me { try me(Data(run(["status", "--json", "--peers=false"]).stdout.utf8)) }

    /// The login a device in the network is signed in with, from `tailscale whois --json <address>`.
    /// A device that answers to a tag and to nobody is nobody's.
    static func login(_ whois: Data) -> String? {
        guard let o = (try? JSONSerialization.jsonObject(with: whois)) as? [String: Any], let node = o["Node"] as? [String: Any],
              (node["Tags"] as? [Any] ?? []).isEmpty, let l = (o["UserProfile"] as? [String: Any])?["LoginName"] as? String,
              !l.isEmpty, l != "tagged-devices" else { return nil }
        return l
    }
    public static func login(at address: String) -> String? {
        guard let r = try? run(["whois", "--json", address], timeout: 4), r.status == 0 else { return nil }
        return login(Data(r.stdout.utf8))
    }

    /// Takes back the plain http address earlier versions had Tailscale share, and only that.
    public static func withdraw(port: UInt16, timeout: TimeInterval = 10) throws {
        guard share(try shared(run(["serve", "status", "--json"], timeout: timeout)), port: port) == .ours else { return }
        _ = try run(["serve", "--http=\(http)", "off"], timeout: timeout)
        guard share(try shared(run(["serve", "status", "--json"], timeout: timeout)), port: port) != .ours else {
            throw Problem("Tailscale still shares the page's address.")
        }
    }
}

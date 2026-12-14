import Foundation
import Security

/// The phone page's own certificate, made on this Mac and sent nowhere: with it the phone accepts only this Mac
/// behind the page's address. A plain http page could be replaced by whoever runs the Wi-Fi while Tailscale is off
/// (security review, 2026-12-14), and a certificate from a public maker would put the Mac's name in a public list.
///
/// Two are made. The "root" is what the user installs on the phone. It is good for this one name only, and the key
/// that could sign more with it is thrown away at once, so nobody can make a second certificate the phone trusts.
/// The page's own certificate, signed with it, stays here with its key, in a file only this user can read.
public struct PhoneCert: Sendable {
    /// Apple's limit for such a certificate is 825 days.
    static let days = 820
    let folder: URL
    public init(folder: URL) { self.folder = folder }

    private var pack: URL { folder.appendingPathComponent("page.p12") }
    private var rootFile: URL { folder.appendingPathComponent("root.der") }
    private var nameFile: URL { folder.appendingPathComponent("name") }
    /// What the user sends to the phone. It holds no secret.
    public var profile: URL { folder.appendingPathComponent("ClockOffice for iPhone.mobileconfig") }
    // The file itself is what is guarded (0600); macOS wants some password around it.
    private static let packWord = "clockoffice"

    /// The name it was made for; nil when there is none.
    public var host: String? {
        guard FileManager.default.fileExists(atPath: pack.path), FileManager.default.fileExists(atPath: profile.path) else { return nil }
        return (try? String(contentsOf: nameFile, encoding: .utf8))
    }

    /// Makes both anew for a name. The phone then needs the new profile.
    public func make(host: String) throws {
        guard host.range(of: #"^[a-z0-9]([a-z0-9.-]{0,250}[a-z0-9])?$"#, options: .regularExpression) != nil, host.contains(".") else {
            throw Tailnet.Problem("This Mac's Tailscale name can't be used in a certificate.")
        }
        let fm = FileManager.default, only: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: only)
        let work = folder.appendingPathComponent(".making-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: only)
        defer { try? fm.removeItem(at: work) } // with the root's key in it
        func at(_ n: String) -> String { work.appendingPathComponent(n).path }
        func ssl(_ args: [String]) throws {
            let r = Shell.run("/usr/bin/openssl", args, cwd: work.path, timeout: 20)
            guard r.status == 0 else { throw Tailnet.Problem("The certificate could not be made: " + Words.clip(r.stderr, 200)) }
        }
        try """
        [req]
        distinguished_name = dn
        prompt = no
        [dn]
        CN = ClockOffice on this Mac
        [root]
        basicConstraints = critical,CA:TRUE,pathlen:0
        keyUsage = critical,keyCertSign
        nameConstraints = critical,permitted;DNS:\(host)
        subjectKeyIdentifier = hash
        [page]
        basicConstraints = critical,CA:FALSE
        keyUsage = critical,digitalSignature
        extendedKeyUsage = serverAuth
        subjectAltName = DNS:\(host)
        authorityKeyIdentifier = keyid
        """.write(toFile: at("conf"), atomically: true, encoding: .utf8)
        func serial() -> String { "0x1" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(30) }
        try ssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", at("root.key")])
        try ssl(["req", "-x509", "-new", "-sha256", "-key", at("root.key"), "-days", String(Self.days), "-config", at("conf"), "-extensions", "root", "-set_serial", serial(), "-out", at("root.pem")])
        try ssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", at("page.key")])
        try ssl(["req", "-new", "-sha256", "-key", at("page.key"), "-config", at("conf"), "-subj", "/CN=ClockOffice phone page", "-out", at("page.csr")])
        try ssl(["x509", "-req", "-sha256", "-in", at("page.csr"), "-CA", at("root.pem"), "-CAkey", at("root.key"), "-set_serial", serial(), "-days", String(Self.days), "-extfile", at("conf"), "-extensions", "page", "-out", at("page.pem")])
        try fm.removeItem(atPath: at("root.key"))
        try ssl(["x509", "-in", at("root.pem"), "-outform", "DER", "-out", at("root.der")])
        try ssl(["pkcs12", "-export", "-inkey", at("page.key"), "-in", at("page.pem"), "-name", "ClockOffice phone page", "-passout", "pass:" + Self.packWord, "-out", at("page.p12")])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: at("page.p12"))
        let root = try Data(contentsOf: URL(fileURLWithPath: at("root.der")))
        try Self.profile(root: root, host: host).write(to: URL(fileURLWithPath: at("profile")))
        try? fm.removeItem(at: nameFile) // until all are in place there is none
        for (from, to) in [("root.der", rootFile), ("page.p12", pack), ("profile", profile)] {
            try? fm.removeItem(at: to)
            try fm.moveItem(atPath: at(from), toPath: to.path)
        }
        try host.write(to: nameFile, atomically: true, encoding: .utf8)
    }

    static func profile(root: Data, host: String, name: String = "ClockOffice") throws -> Data {
        let one: [String: Any] = [
            "PayloadType": "com.apple.security.root", "PayloadVersion": 1, "PayloadUUID": UUID().uuidString,
            "PayloadIdentifier": "io.github.marykovziridze.clockoffice.phone.root", "PayloadDisplayName": "ClockOffice on this Mac",
            "PayloadContent": root,
        ]
        let all: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1, "PayloadUUID": UUID().uuidString, "PayloadContent": [one],
            "PayloadIdentifier": "io.github.marykovziridze.clockoffice.phone", "PayloadDisplayName": name,
            "PayloadDescription": "Lets this iPhone recognise your own Mac behind the ClockOffice page. It is good for \(host) only.",
        ]
        return try PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0)
    }

    /// The certificate with its key, for the door. Read into memory only, not into the keychain, where macOS allows it.
    public func identity() throws -> SecIdentity {
        var options: [String: Any] = [kSecImportExportPassphrase as String: Self.packWord]
        if #available(macOS 15.0, *) { options[kSecImportToMemoryOnly as String] = true }
        var items: CFArray?
        guard let d = try? Data(contentsOf: pack), SecPKCS12Import(d as CFData, options as CFDictionary, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first, let id = first[kSecImportItemIdentity as String] else {
            throw Tailnet.Problem("The phone page's certificate can't be read. Make a new one in the Phone page menu.")
        }
        return id as! SecIdentity
    }

    /// When it runs out.
    public var ends: Date? {
        guard let id = try? identity() else { return nil }
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(id, &cert) == errSecSuccess, let cert,
              let v = SecCertificateCopyValues(cert, [kSecOIDX509V1ValidityNotAfter] as CFArray, nil) as? [String: [String: Any]],
              let n = (v[kSecOIDX509V1ValidityNotAfter as String]?[kSecPropertyKeyValue as String] as? NSNumber)?.doubleValue else { return nil }
        return Date(timeIntervalSinceReferenceDate: n)
    }
    var root: Data? { try? Data(contentsOf: rootFile) }
}

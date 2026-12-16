import CryptoKit
import Foundation
import Testing
@testable import ClockOfficeCore

private final class Posts: @unchecked Sendable {
    private let l = NSLock(); private var list: [URLRequest] = []; var status = 201
    var all: [URLRequest] { l.withLock { list } }
    func take(_ r: URLRequest) -> Int { l.withLock { list.append(r); return status } }
}
private func file() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("push-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d.appendingPathComponent("push.json")
}
private let phone = "https://web.push.apple.com/QNxAbc_123"
private func plain64(_ s: Substring) -> Data { var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/"); while t.count % 4 != 0 { t += "=" }; return Data(base64Encoded: t)! }

@Test func theMacCallsAppleAndNobodyElse() {
    for bad in ["", "http://web.push.apple.com/a", "https://evil.example/a", "https://web.push.apple.com.evil.example/a", "https://evilpush.apple.com/a", "https://me@web.push.apple.com/a",
                "https://web.push.apple.com:8443/a", "https://127.0.0.1:47863/permission", "https://web.push.apple.com", "https://web.push.apple.com/", "file:///etc/passwd", "https://web.push.apple.com/" + String(repeating: "a", count: 1000)] {
        #expect(PhonePush.allowed(bad) == nil, "\(bad.prefix(60))"); #expect(!PhonePush(file: file()).add(bad))
    }
    for bad in ["https://fcm.googleapis.com.evil.example/a", "https://evilfcm.googleapis.com/a", "https://fcm.googleapis.com/", "http://fcm.googleapis.com/fcm/send/a"] { #expect(PhonePush.allowed(bad) == nil, "\(bad)") }
    for good in [phone, "https://fcm.googleapis.com/fcm/send/dXk2:APA91b", "https://updates.push.services.mozilla.com/wpush/v2/gAAAA"] { #expect(PhonePush.allowed(good) != nil, "\(good)") }
}

@Test func aNudgeIsEmptyAndSignedByThisMac() async throws {
    let f = file(), posts = Posts(), push = PhonePush(file: f) { posts.take($0) }
    #expect(await push.nudge() == []); #expect(posts.all.isEmpty); #expect(!push.isOn)
    let key = try #require(push.publicKey)
    #expect(push.add(phone)); #expect(push.add(phone)); #expect(push.isOn)
    #expect(await push.nudge() == [201])
    let r = try #require(posts.all.first)
    #expect(posts.all.count == 1); #expect(r.url?.absoluteString == phone); #expect(r.httpMethod == "POST"); #expect(r.httpBody?.isEmpty == true)
    let auth = try #require(r.value(forHTTPHeaderField: "Authorization"))
    #expect(auth.hasSuffix(", k=" + key))
    let token = auth.dropFirst("vapid t=".count).split(separator: ",")[0].split(separator: ".")
    let claims = try JSONSerialization.jsonObject(with: plain64(token[1])) as! [String: Any]
    #expect(claims["aud"] as? String == "https://web.push.apple.com")
    let left = Double(claims["exp"] as! Int) - Date().timeIntervalSince1970
    #expect(left > 0 && left <= 86_400)
    let pub = try P256.Signing.PublicKey(x963Representation: plain64(Substring(key)))
    #expect(pub.isValidSignature(try .init(rawRepresentation: plain64(token[2])), for: Data((token[0] + "." + token[1]).utf8)))
    // Nothing that names the user goes along.
    let all = (r.allHTTPHeaderFields ?? [:]).values.joined() + String(decoding: plain64(token[1]), as: UTF8.self)
    for name in [NSUserName(), NSFullUserName(), Host.current().localizedName ?? "-"] where name.count > 2 { #expect(!all.contains(name)) }
    // Kept across a restart, for this user only; a phone Apple no longer knows is forgotten.
    #expect(PhonePush(file: f).publicKey == key); #expect(PhonePush(file: f).isOn)
    #expect(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int == 0o600)
    posts.status = 500; _ = await push.nudge(); #expect(push.isOn)
    posts.status = 410; _ = await push.nudge(); #expect(!push.isOn)
    for i in 0..<9 { #expect(push.add(phone + String(i))) }
    posts.status = 201
    #expect(await push.nudge().count == PhonePush.limit)
}

private func due(_ n: inout PhoneNudge, _ asking: [(String, Date)], idle: TimeInterval, now: Date) -> Bool { n.due(asking.map { (key: $0.0, since: $0.1) }, idle: idle, now: now) }

@Test func thePhoneIsToldOnceAndOnlyWhenTheUserIsAway() {
    var n = PhoneNudge()
    let t = Date(timeIntervalSince1970: 100_000)
    // At the Mac: nothing.
    do { let d = due(&n, [("a", t)], idle: 5, now: t.addingTimeInterval(60)); #expect(d == false) }
    // Away for two minutes: once.
    do { let d = due(&n, [("a", t)], idle: 121, now: t.addingTimeInterval(121)); #expect(d == true) }
    do { let d = due(&n, [("a", t)], idle: 400, now: t.addingTimeInterval(400)); #expect(d == false) }
    // Another question, soon after and later: told together, a minute apart from the last.
    var m = PhoneNudge()
    do { let d = due(&m, [("a", t)], idle: 200, now: t.addingTimeInterval(200)); #expect(d == true) }
    do { let d = due(&m, [("a", t), ("b", t.addingTimeInterval(210))], idle: 215, now: t.addingTimeInterval(215)); #expect(d == false) }
    do { let d = due(&m, [("a", t), ("b", t.addingTimeInterval(210)), ("c", t.addingTimeInterval(230))], idle: 265, now: t.addingTimeInterval(265)); #expect(d == true) }
    do { let d = due(&m, [("a", t), ("b", t.addingTimeInterval(210)), ("c", t.addingTimeInterval(230))], idle: 900, now: t.addingTimeInterval(900)); #expect(d == false) }
    // A question that was already there when the user left was seen: no nudge for it.
    var o = PhoneNudge()
    do { let d = due(&o, [("old", t)], idle: 300, now: t.addingTimeInterval(4000)); #expect(d == false) }
}

@Test func aQuestionSeenOnThePhoneIsNotToldAndTheNextOneIs() {
    var n = PhoneNudge()
    let t = Date(timeIntervalSince1970: 100_000)
    n.saw(["a"])
    do { let d = due(&n, [("a", t)], idle: 200, now: t.addingTimeInterval(200)); #expect(d == false) }
    do { let d = due(&n, [("a", t), ("b", t.addingTimeInterval(210))], idle: 220, now: t.addingTimeInterval(220)); #expect(d == true) }
}

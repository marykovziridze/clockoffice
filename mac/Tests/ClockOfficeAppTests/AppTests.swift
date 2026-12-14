import Foundation
import Testing
@testable import ClockOffice
@testable import ClockOfficeCore

/// The app's own code, which the core tests cannot reach: what a conversation's text becomes on screen.

private func links(_ markdown: String) -> [String] {
    let a = Prose.styled(markdown, links: true)
    // Letter by letter: read by whole characters, a link that an accent follows loses its last letter.
    return a.runs.compactMap { run in
        var words = String.UnicodeScalarView()
        words.append(contentsOf: a.unicodeScalars[run.range])
        return run.link.map { "\(String(words))>\($0.host ?? $0.scheme ?? "?")" }
    }
}

@Test func twoLinksThatReadAsOneAddressAreNeitherALink() {
    // Verifiers 16, 17 and 18 (2026-11-17): "https://good.example" followed at once by "/login" that goes to
    // another site reads as one address. Nothing visible between them: both lose their link.
    let unseen = ["", "\u{200B}", "\u{2060}", "\u{00AD}", "\u{FE0F}", "\u{0301}", "\u{200D}", "\u{200A}", "\u{3164}", "\u{200B}\u{FEFF}"]
    for mid in unseen {
        let got = links("[https://good.example](https://good.example)\(mid)[/login](https://evil.example)")
        #expect(got.isEmpty, "between the links: \(mid.unicodeScalars.map { String($0.value, radix: 16) }), still linked: \(got)")
    }
    // A space the eye sees separates them: two links, each going where it says.
    #expect(links("[https://good.example](https://good.example) [the docs](https://docs.example)").count == 2)
    #expect(links("see [one](https://a.example/one) and [two](https://b.example/two)").count == 2)
}

@Test func aLinkWhoseWordsNameAnotherSiteIsPlainWords() {
    for words in ["https://good.example", "HTTPS://GOOD.EXAMPLE", "h\u{200B}ttps://good.example", "https\u{200B}://good.example",
                  "ht\u{00AD}tps://good.example", "https://good.example\u{200D}", "\u{202E}elpmaxe.doog//:sptth\u{202C}",
                  "https://\u{202E}elpmaxe.doog\u{202C}"] {
        #expect(links("[\(words)](https://evil.example)").isEmpty, "\(words.unicodeScalars.map { String($0.value, radix: 16) })")
    }
    #expect(links("[https://good.example](https://good.example)") == ["https://good.example>good.example"])
    // An accent after a link is part of the text, and the link under the words before it still goes where it says.
    #expect(links("[https://good.example](https://good.example)\u{0301} and more") == ["https://good.example>good.example"])
    #expect(links("[the docs](https://docs.example)") == ["the docs>docs.example"])
}

@Test func aConversationsTextHasLinksAgain() {
    // Off on 2026-11-17 (a click seemed to do nothing), on again 2026-11-18 after the user's real click in a traced
    // build reached the handler and opened the file (T-23). Web addresses and existing files are links, underlined.
    #expect(Prose.linksOn)
    let web = Prose.styled("see https://example.com/docs here", folder: "/tmp")
    #expect(web.runs.contains { $0.link != nil && $0.underlineStyle == .single })
    let folder = Prose.styled("/tmp is a folder", folder: "/tmp")
    #expect(folder.runs.contains { $0.link != nil })
    // What a click may do is still decided by Linker: a program named in a message is never a link that runs it.
    let tool = Prose.styled("open `/usr/bin/true` now", folder: "/tmp")
    for run in tool.runs { if let url = run.link { #expect(Linker.click(Linker.outer(url) ?? url) != .edit("/usr/bin/true", line: nil)) } }
}

/// macOS's login service stopped answering on 2026-12-14, and the right-click menu waited for it with the whole app.
@MainActor @Test func theMenuOpensWhileMacOSDoesNotAnswerAboutLogin() async throws {
    let never = DispatchSemaphore(value: 0)
    let login = LoginItem(read: { never.wait(); return true }, change: { _ in })
    let bar = MenuBar(store: Store(fixture: [], replyable: []), visible: false, login: login)
    let started = Date()
    let menu = bar.buildMenu()
    #expect(Date().timeIntervalSince(started) < 2)
    let entry = try #require(menu.items.first { $0.title == "Open at login" })
    #expect(entry.action == nil); #expect(entry.state == .off)
    for _ in 0..<3 { never.signal() }
    for _ in 0..<100 where login.on == nil { try await Task.sleep(nanoseconds: 20_000_000) }
    #expect(login.on == true)
}

@MainActor @Test func theMacIsKeptAwakeOnlyForThePhonePageAndOnlyOnTheCharger() {
    func claims() -> Int {
        Shell.run("/usr/bin/pmset", ["-g", "assertions"]).stdout.split(separator: "\n")
            .filter { $0.contains("pid \(ProcessInfo.processInfo.processIdentifier)(") && $0.contains("PreventUserIdleSystemSleep") && $0.contains("phone page") }.count
    }
    var charger = true
    let awake = KeepAwake(plugged: { charger })
    #expect(claims() == 0)
    awake.wanted = true
    #expect(awake.held); #expect(claims() == 1)
    charger = false; awake.settle()
    #expect(!awake.held); #expect(claims() == 0)
    charger = true; awake.settle(); awake.settle()
    #expect(claims() == 1)
    awake.wanted = false
    #expect(!awake.held); #expect(claims() == 0)
}

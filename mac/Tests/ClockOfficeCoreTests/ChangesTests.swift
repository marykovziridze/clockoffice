import Testing
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
@testable import ClockOfficeCore

private func folder() -> URL {
    let d = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("changes-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d
}
private func git(_ d: URL, _ a: String...) { _ = Shell.run("/usr/bin/git", ["-C", d.path, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + a) }
private func put(_ d: URL, _ name: String, _ s: String) { try! s.write(to: d.appendingPathComponent(name), atomically: true, encoding: .utf8) }
private func png(_ u: URL, _ w: Int, _ h: Int) {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
}

@Test func whatIsChangedIsReadFileByFileAndSecretsStayOnTheMac() throws {
    let d = folder(); git(d, "init", "-q")
    put(d, "a.txt", "one\ntwo\nthree\n"); put(d, "gone.txt", "x\n"); put(d, "náme ü.txt", ""); put(d, ".env", "A=1\n")
    git(d, "add", "-A"); git(d, "commit", "-qm", "x")
    #expect(Changes.read(in: d.path)?.files.isEmpty == true)
    put(d, "a.txt", "one\n2\nthree\npassword=hunter2\n"); try FileManager.default.removeItem(at: d.appendingPathComponent("gone.txt"))
    put(d, "fresh.txt", "hi\nyou\n"); put(d, ".env", "A=verysecretvalue\n"); png(d.appendingPathComponent("design.png"), 40, 80)
    try FileManager.default.createSymbolicLink(atPath: d.appendingPathComponent("link.txt").path, withDestinationPath: "/etc/hosts")
    let c = try #require(Changes.read(in: d.path)), by = Dictionary(uniqueKeysWithValues: c.files.map { ($0.path, $0) })
    let a = try #require(by["a.txt"])
    #expect(a.added == 2 && a.removed == 1); #expect(a.lines?.contains("-two") == true); #expect(a.lines?.joined().contains("hunter2") == false)
    #expect(by["gone.txt"]?.kind == "deleted"); #expect(by["fresh.txt"]?.lines == ["+hi", "+you"]); #expect(by["fresh.txt"]?.kind == "new")
    #expect(by[".env"]?.lines == nil && by[".env"]?.why != nil); #expect(by["design.png"]?.picture != nil); #expect(by["link.txt"]?.lines == nil)
    #expect(!String(decoding: try JSONEncoder().encode(c), as: UTF8.self).contains("verysecretvalue"))
    #expect(!String(decoding: try JSONEncoder().encode(c), as: UTF8.self).contains(d.path))
    // Nothing was written: no lock, no program the repository names.
    git(d, "config", "diff.external", "/usr/bin/touch \(d.path)/ran"); git(d, "config", "core.fsmonitor", "/usr/bin/touch \(d.path)/ran")
    _ = Changes.read(in: d.path); #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("ran").path))
    #expect(Changes.read(in: folder().path) == nil)
    let young = folder(); git(young, "init", "-q"); put(young, "x.txt", "1\n"); git(young, "add", "x.txt"); #expect(Changes.read(in: young.path)?.files.map(\.path) == ["x.txt"])
}

@Test func thePicturesClaudeLookedAtBelongToItsWords() throws {
    let d = folder(), shot = d.appendingPathComponent("shot.png"); png(shot, 30, 60)
    PastedPictures.folder = d.appendingPathComponent("kept").path
    let b64 = try Data(contentsOf: shot).base64EncodedString()
    let image: [String: Any] = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": b64]]
    func line(_ type: String, _ content: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: ["type": type, "uuid": UUID().uuidString, "message": ["content": content]], options: [.withoutEscapingSlashes]), as: UTF8.self) }
    let file = d.appendingPathComponent("s.jsonl")
    try [line("user", "draw it"),
         line("assistant", [["type": "tool_use", "id": "r1", "name": "Read", "input": ["file_path": shot.path]]]),
         line("user", [["type": "tool_result", "tool_use_id": "r1", "content": [image]]]),
         line("assistant", [["type": "text", "text": "Here it is."]]),
         line("assistant", [["type": "tool_use", "id": "m1", "name": "mcp__figma__shot", "input": [:] as [String: Any]]]),
         line("user", [["type": "tool_result", "tool_use_id": "m1", "content": [image]]]),
         line("assistant", [["type": "text", "text": "And from Figma."]]),
         line("user", "thanks")].joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    let t = Transcript.recent(file: file.path, limit: 9)
    #expect(t.map(\.who) == [.you, .assistant, .you]); #expect(t[1].text == "And from Figma.")
    #expect(t[1].looked.count == 2 && t[1].looked.first == shot.path); #expect(t[0].looked.isEmpty && t[2].looked.isEmpty)
    #expect(PhoneFiles.shape(shot.path)! == (30, 60))
}

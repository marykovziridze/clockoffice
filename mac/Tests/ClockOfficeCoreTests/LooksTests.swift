import Testing
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
@testable import ClockOfficeCore

private func folder() -> URL {
    let d = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("looks-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d
}
private func png(_ u: URL, _ w: Int, _ h: Int) {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil); CGImageDestinationFinalize(d)
}

/// Run by `aMessageCarriesThePicturesThatCameWithIt`: both need the one folder pasted pictures go to.
func thePicturesClaudeLookedAtBelongToItsWords() throws {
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

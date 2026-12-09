import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
import ClockOfficeCore
@testable import ClockOffice

/// T-52: a message with a picture is shown at once, as it will look, and stays until the session's record carries
/// it: the conversation no longer loses it for a moment and then grows again.

private let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
private let echo = Store.Echo(words: "look", pictures: ["/tmp/a.png"], at: sentAt)

@MainActor @Test func echoStaysUntilTheRecordHasTheMessage() {
    let older = Turn(id: "1", who: .you, text: "earlier", at: sentAt.addingTimeInterval(-60))
    let claude = Turn(id: "2", who: .assistant, text: "ok", at: sentAt.addingTimeInterval(5))
    #expect(!Store.landed(echo, in: []))
    #expect(!Store.landed(echo, in: [older, claude]))
    #expect(Store.landed(echo, in: [older, Turn(id: "3", who: .you, text: "anything", at: sentAt.addingTimeInterval(1))]))
}

@MainActor @Test func aMessageOfTheUsersFromJustBeforeCountsOnlyWhenItIsThisOne() {
    let justBefore = sentAt.addingTimeInterval(-1)
    #expect(!Store.landed(echo, in: [Turn(id: "1", who: .you, text: "something else", at: justBefore)]),
            "a second message sent right after the first is not taken for the first")
    #expect(Store.landed(echo, in: [Turn(id: "1", who: .you, text: "look", at: justBefore, pictures: ["/tmp/a.png"])]))
    #expect(!Store.landed(echo, in: [Turn(id: "1", who: .you, text: "look", at: nil)]), "no time, no match")
}

@MainActor @Test func onlyPictureFilesShowAsPictures() {
    #expect(Attach.pictures(["/x/Shot.PNG", "/x/notes.pdf", "/x/photo.jpeg", "/x/png"]) == ["/x/Shot.PNG", "/x/photo.jpeg"])
}

@MainActor @Test func aPicturesShapeComesFromItsFileAlone() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("echo-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("tall.png")
    let ctx = CGContext(data: nil, width: 30, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(dest))
    #expect(Pictures.shape(url.path) == CGSize(width: 30, height: 80))
    #expect(Pictures.shape(dir.appendingPathComponent("gone.png").path) == nil)
}

@MainActor @Test func aMessageSentToAWorkingSessionWaitsLongerForItsRecord() {
    #expect(Store.Echo(words: "a", pictures: [], at: sentAt).keep == 90)
    #expect(Store.Echo(words: "a", pictures: [], at: sentAt, queued: true).keep > 120, "real records came up to 117 s later")
}

@MainActor @Test func messagesReadBeforeStayWhenNewerOnesCome() {
    func t(_ id: String) -> Turn { Turn(id: id, who: .you, text: id) }
    let before = ["a", "b", "c", "d"].map(t)
    let now = ["b", "c", "d", "e"].map(t)   // the record read from its end: "a" fell out, "e" is new
    #expect(Store.keeping(before, now).map(\.id) == ["a", "b", "c", "d", "e"])
    #expect(Store.keeping([], now).map(\.id) == ["b", "c", "d", "e"])
    #expect(Store.keeping(["x", "y"].map(t), now).map(\.id) == ["b", "c", "d", "e"], "nothing in common: the new reading")
}

@Test func claudesTurnKeepsItsFirstIdAsItGrows() throws {
    let f = FileManager.default.temporaryDirectory.appendingPathComponent("turn-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: f) }
    func said(_ id: String, _ text: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: ["type": "assistant", "uuid": id,
            "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]), encoding: .utf8)!
    }
    try [said("first", "Looking."), said("second", "Done.")].joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
    let turns = Transcript.recent(file: f.path, limit: 4)
    #expect(turns.map(\.id) == ["first"])
    #expect(turns.map(\.text) == ["Done."])
}

@Test func aDropOnTheWindowIsTakenAsAFileThenAPromiseThenAPicture() {
    #expect(Attach.route(readableFiles: 1, promises: 1, picture: true) == .files)
    // A file that is named but cannot be read counts for nothing: the promise or the picture is taken instead.
    #expect(Attach.route(readableFiles: 0, promises: 1, picture: true) == .promises)
    #expect(Attach.route(readableFiles: 0, promises: 0, picture: true) == .picture)
    #expect(Attach.route(readableFiles: 0, promises: 0, picture: false) == .nothing)
}

@Test func aFileInATemporaryPlaceIsCopiedNotAttachedByItsPath() {
    #expect(Attach.passing("/var/folders/ab/xyz/T/TemporaryItems/NSIRD_screencaptureui_Qx1/Screenshot 2026-12-09 at 15.39.40.png"))
    #expect(Attach.passing("/private/var/folders/ab/xyz/T/shot.png"))
    #expect(Attach.passing("/custom/tmp/shot.png", temporary: "/custom/tmp"))
    #expect(!Attach.passing("/Users/someone/Desktop/shot.png"))
    #expect(!Attach.passing("/Users/someone/Library/CloudStorage/OneDrive-X/Desktop/shot.png"))
}

import Testing
import Foundation
@testable import ClockOfficeCore

/// T-52: a message the app typed with files reads back from the session's record as it was shown when sent,
/// and a message sent while the session was working shows at all.

private let shot = "/Users/me/Library/Application Support/ClockOffice/attachments/Pasted-2026-12-09 at 12.42.png"

@Test func composeReadsBackToTheSameWordsAndFiles() throws {
    let files = [shot, "/tmp/notes.pdf", "/tmp/b.jpg"]
    let a = try #require(Reply.attached(Reply.compose(text: "look at this", files: files)))
    #expect(a.words == "look at this")
    #expect(a.files == files)
    let only = try #require(Reply.attached(Reply.compose(text: "", files: [shot])))
    #expect(only.words == "", "the 'See' put in for a message of files only is not the user's word")
    #expect(Reply.attached("see (file: not a path)") == nil)
    #expect(Reply.attached("just words") == nil)
}

@Test func aSentMessagesPicturesShowAsPicturesAndOtherFilesAsACount() {
    let s = Reply.shown(words: "look", files: [shot, "/tmp/notes.pdf"])
    #expect(s.pictures == [shot])
    #expect(s.words == "look + 1 file")
    #expect(Reply.shown(words: "", files: [shot]).words == "")
}

@Test func theRecordedMessageReadsAsTheBubbleShownWhenItWasSent() throws {
    let f = tempDir().appendingPathComponent("t.jsonl")
    try [
        assistantText("Send me the screenshot."),
        line(["type": "user", "timestamp": "2026-12-09T11:42:50.000Z",
              "message": ["role": "user", "content": Reply.compose(text: "this jumps", files: [shot, "/tmp/notes.pdf"])]]),
    ].joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
    let last = try #require(Transcript.recent(file: f.path, limit: 2).last)
    let sent = Reply.shown(words: "this jumps", files: [shot, "/tmp/notes.pdf"])
    #expect(last.who == .you)
    #expect(last.text == sent.words, "no path list in the words")
    #expect(last.pictures == sent.pictures, "a path with spaces, in double quotes, is still a picture")
}

@Test func aMessageSentWhileTheSessionWorkedShows() throws {
    let f = tempDir().appendingPathComponent("t.jsonl")
    try [
        assistantText("Working on it."),
        line(["type": "queue-operation", "operation": "enqueue", "content": "sounds good"]),
        line(["type": "attachment", "timestamp": "2026-12-08T20:29:49.776Z", "uuid": "q1",
              "attachment": ["type": "queued_command", "prompt": "sounds good", "commandMode": "prompt"]]),
        line(["type": "attachment", "uuid": "q2",
              "attachment": ["type": "queued_command", "prompt": "<task-notification>x</task-notification>", "commandMode": "task-notification"]]),
        assistantText("Done."),
    ].joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
    let turns = Transcript.recent(file: f.path, limit: 8)
    try #require(turns.map(\.text) == ["Working on it.", "sounds good", "Done."], "once, and a tool's own queued note stays hidden")
    #expect(turns[1].who == .you)
    #expect(turns[1].at != nil)
}

@Test func anAnswerGivenInAQuestionDialogShowsAsTheUsersMessage() throws {
    let f = tempDir().appendingPathComponent("t.jsonl")
    try [
        assistantText("Which one?"),
        line(["type": "user", "timestamp": "2026-12-09T15:00:00.000Z", "uuid": "a1",
              "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "x", "content": "The user answered: …"]]],
              "toolUseResult": ["questions": [["question": "Colour?"], ["question": "Tone?"]],
                                "answers": ["Tone?": "playful", "Colour?": "light"]]]),
        line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "y", "content": "ok"]]]]),
    ].joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
    let turns = Transcript.recent(file: f.path, limit: 4)
    try #require(turns.count == 2)
    #expect(turns[1].who == .you)
    #expect(turns[1].text == "light\nplayful", "in the order the questions were asked; other tool results stay hidden")
}

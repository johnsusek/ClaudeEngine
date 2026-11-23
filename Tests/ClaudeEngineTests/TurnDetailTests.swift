import Foundation
import Testing
@testable import ClaudeEngine

/// What a transcript view reads from a turn beyond its messages: dates, line counts and items.
struct TurnDetailTests {
  func transcript(_ frames: [JSONValue]) throws -> Transcript {
    var transcript = Transcript()
    for frame in frames { transcript.apply(try Message.decode(frame, from: try frame.encoded())) }
    return transcript
  }

  func date(_ text: String) throws -> Date {
    try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
  }

  @Test func framesCarryDates() throws {
    let dated: JSONValue = ["type": "user", "timestamp": "2026-11-20T17:42:40.375Z", "message": ["content": "hi"]]
    let whole: JSONValue = ["type": "user", "timestamp": "2026-11-20T17:42:40Z", "message": ["content": "hi"]]
    let undated: JSONValue = ["type": "system", "subtype": "status"]

    #expect(try Message.decode(dated, from: dated.encoded()).timestamp == date("2026-11-20T17:42:40.375Z"))
    #expect(try Message.decode(whole, from: whole.encoded()).timestamp == date("2026-11-20T17:42:40.000Z"))
    #expect(try Message.decode(undated, from: undated.encoded()).timestamp == nil)
  }

  @Test func recordedTurnHasStartAndResultDuration() throws {
    var transcript = Transcript()
    for message in try fixtureMessages("turn") { transcript.apply(message) }
    let turn = try #require(transcript.turns.first)
    let call = try #require(transcript.toolCalls.first)

    #expect(turn.startedAt == (try date("2026-11-20T17:42:40.295Z")))
    #expect(turn.duration == .milliseconds(3755))
    #expect(call.startedAt == (try date("2026-11-20T17:42:40.295Z")))
    #expect(call.endedAt == (try date("2026-11-20T17:42:40.375Z")))
    #expect(call.duration == .milliseconds(80))
  }

  @Test func turnWithoutResultSpansItsFrames() throws {
    var transcript = try transcript([
      ["type": "user", "isReplay": true, "timestamp": "2026-11-20T10:00:00.000Z", "message": ["content": "Go"], "parent_tool_use_id": nil],
      ["type": "assistant", "timestamp": "2026-11-20T10:00:02.000Z", "message": ["id": "m", "model": "x", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "sleep 60"]]]], "parent_tool_use_id": nil],
      ["type": "system", "subtype": "status"],
      ["type": "user", "timestamp": "2026-11-20T10:01:52.500Z", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "ok"]]], "parent_tool_use_id": nil]
    ])
    let running = try #require(transcript.turns.first)

    #expect(running.startedAt == (try date("2026-11-20T10:00:00.000Z")))
    #expect(running.duration == nil)
    #expect(transcript.toolCall("t1")?.duration == .milliseconds(110_500))

    transcript.endTurn()
    #expect(transcript.turns.first?.duration == .milliseconds(112_500))
  }
}

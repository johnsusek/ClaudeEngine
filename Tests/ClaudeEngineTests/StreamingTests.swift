import Foundation
import Testing
@testable import ClaudeEngine

struct StreamingMessageTests {
  func decode(_ frame: JSONValue) throws -> Message { try Message.decode(frame, from: try frame.encoded()) }

  func event(_ event: JSONValue, parent: JSONValue = nil) -> JSONValue {
    ["type": "stream_event", "event": event, "parent_tool_use_id": parent]
  }

  func assistant(_ blocks: JSONValue, parent: JSONValue = nil) -> JSONValue {
    ["type": "assistant", "message": ["id": "m", "model": "x", "content": blocks], "parent_tool_use_id": parent]
  }

  @Test func recordedTurnHandsEachBlockToTheTranscript() throws {
    var streaming = StreamingMessage()
    var snapshots: [[StreamingMessage.Block]] = []

    for message in try fixtureMessages("turn") where streaming.apply(message) { snapshots.append(streaming.blocks) }

    let toolId = "toolu_01358G6u6kYjncpfC8f8GXKE"
    let input = #"{"command": "touch probe.txt", "description": "Create empty probe.txt in working directory"}"#

    #expect(snapshots.first == [.toolUse(id: toolId, name: "Bash", partialInput: "")])
    #expect(snapshots.contains([.toolUse(id: toolId, name: "Bash", partialInput: input)]))
    #expect(snapshots.contains([.text("Done. `prob")]))
    #expect(snapshots.contains([.text("Done. `probe.txt` was created in the working directory.")]))
    #expect(snapshots.last == [])
    #expect(snapshots.allSatisfy { $0.count <= 1 })
    #expect(streaming.messageId == nil)
  }

  /// What a UI shows after every frame: the transcript's blocks, then the streaming ones.
  @Test func transcriptPlusStreamingNeverRepeatsOrDropsABlock() throws {
    var transcript = Transcript()
    var streaming = StreamingMessage()
    var shownText = ""
    var shownTools: [String] = []

    for message in try fixtureMessages("turn") {
      transcript.apply(message)
      streaming.apply(message)

      var text = ""
      var tools: [String] = []

      for case .assistant(let assistant) in transcript.messages.map(\.kind) {
        for block in assistant.message.content {
          if case .text(let committed) = block { text += committed }
          if case .toolUse(let id, _, _) = block { tools.append(id) }
        }
      }

      for block in streaming.blocks {
        if case .text(let partial) = block { text += partial }
        if case .toolUse(let id, _, _) = block { tools.append(id) }
      }

      #expect(text.hasPrefix(shownText))
      #expect(tools.starts(with: shownTools))
      shownText = text
      shownTools = tools
    }

    #expect(shownText == "Done. `probe.txt` was created in the working directory.")
    #expect(shownTools == ["toolu_01358G6u6kYjncpfC8f8GXKE"])
    #expect(streaming.blocks.isEmpty)
  }

  @Test func eachAssistantFrameRemovesTheOldestBlocks() throws {
    var streaming = StreamingMessage()
    let frames: [JSONValue] = [
      event(["type": "message_start", "message": ["id": "msg_1", "model": "x"]]),
      event(["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]]),
      event(["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "Hmm"]]),
      event(["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig"]]),
      event(["type": "content_block_stop", "index": 0]),
      event(["type": "content_block_start", "index": 1, "content_block": ["type": "text", "text": ""]]),
      event(["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "Hi"]])
    ]

    for frame in frames { streaming.apply(try decode(frame)) }
    #expect(streaming.messageId == "msg_1")
    #expect(streaming.blocks == [.thinking("Hmm"), .text("Hi")])

    // The thinking block's frame arrives late, after the next block started.
    #expect(streaming.apply(try decode(assistant([["type": "thinking", "thinking": "Hmm", "signature": "sig"]]))))
    #expect(streaming.blocks == [.text("Hi")])

    streaming.apply(try decode(event(["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": " there"]])))
    #expect(streaming.blocks == [.text("Hi there")])

    streaming.apply(try decode(assistant([["type": "text", "text": "Hi there"]])))
    #expect(streaming.blocks.isEmpty)
    #expect(!streaming.apply(try decode(event(["type": "content_block_stop", "index": 1]))))
    #expect(!streaming.apply(try decode(event(["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "late"]]))))
    #expect(streaming.blocks.isEmpty)
  }

  @Test func subagentFramesAreIgnoredAndBoundariesReset() throws {
    var streaming = StreamingMessage()
    let start: JSONValue = ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": "Main"]]

    #expect(!streaming.apply(try decode(event(start, parent: "agent-1"))))
    streaming.apply(try decode(event(start)))
    #expect(!streaming.apply(try decode(assistant([["type": "text", "text": "Sub"]], parent: "agent-1"))))
    #expect(streaming.blocks == [.text("Main")])

    // An interrupted message never gets its assistant frame; the next message or the result clears it.
    streaming.apply(try decode(event(["type": "message_start", "message": ["id": "msg_2", "model": "x"]])))
    #expect(streaming.blocks.isEmpty)

    streaming.apply(try decode(event(start)))
    #expect(streaming.apply(try decode(["type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "duration_ms": 5, "duration_api_ms": 4])))
    #expect(streaming.blocks.isEmpty)
    #expect(streaming.messageId == nil)
  }
}

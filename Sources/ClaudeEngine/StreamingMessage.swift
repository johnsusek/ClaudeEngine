import Foundation

/// The assistant message being written, folded from main-thread stream events.
/// `blocks` holds only what no `assistant` frame has delivered yet, so a UI that shows a
/// `Transcript` followed by `blocks` never shows a block twice and never shows a gap.
public struct StreamingMessage: Sendable {
  public enum Block: Sendable, Hashable {
    case text(String)
    case thinking(String)
    /// `partialInput` is the input JSON received so far, which rarely parses until the block ends.
    case toolUse(id: String, name: String, partialInput: String)
    /// A block type with no partial form, such as redacted thinking.
    case other(ContentBlock)
  }

  /// The id from `message_start`.
  public private(set) var messageId: String?
  private var entries: [(index: Int, block: Block)] = []

  /// Undelivered blocks, oldest first.
  public var blocks: [Block] { entries.map(\.block) }

  public init() {}

  /// Feeds one message. Returns true when `blocks` changed.
  @discardableResult
  public mutating func apply(_ message: Message) -> Bool {
    switch message.kind {
    case .streamEvent(let stream) where stream.parentToolUseId == nil:
      return apply(stream.event)
    case .assistant(let assistant) where assistant.parentToolUseId == nil:
      // The CLI sends each block's `assistant` frame before that block's `content_block_stop`.
      let delivered = min(assistant.message.content.count, entries.count)
      entries.removeFirst(delivered)
      return delivered > 0
    case .result:
      return reset(messageId: nil)
    default:
      return false
    }
  }

  private mutating func apply(_ event: StreamEvent.Event) -> Bool {
    switch event {
    case .messageStart(let id, _):
      return reset(messageId: id)
    case .contentBlockStart(let index, let block):
      entries.append((index, Self.partial(block)))
      return true
    case .contentBlockDelta(let index, let delta):
      guard let position = entries.firstIndex(where: { $0.index == index }) else { return false }

      switch (entries[position].block, delta) {
      case (.text(let text), .text(let added)):
        entries[position].block = .text(text + added)
      case (.thinking(let text), .thinking(let added)):
        entries[position].block = .thinking(text + added)
      case (.toolUse(let id, let name, let partialInput), .inputJSON(let added)):
        entries[position].block = .toolUse(id: id, name: name, partialInput: partialInput + added)
      default:
        return false
      }

      return true
    default:
      // A stopped block stays until its `assistant` frame delivers it.
      return false
    }
  }

  private mutating func reset(messageId: String?) -> Bool {
    let hadBlocks = !entries.isEmpty
    entries = []
    self.messageId = messageId
    return hadBlocks
  }

  private static func partial(_ block: ContentBlock) -> Block {
    switch block {
    case .text(let text): .text(text)
    case .thinking(let text, _): .thinking(text)
    case .toolUse(let id, let name, _): .toolUse(id: id, name: name, partialInput: "")
    default: .other(block)
    }
  }
}

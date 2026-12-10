// snippet.hide
import ClaudeEngine
import Foundation

let transcriptURL = URL(filePath: NSHomeDirectory()).appending(path: ".claude/projects/example/session.jsonl")

// snippet.show
let text = try String(contentsOf: transcriptURL, encoding: .utf8)

for line in text.split(separator: "\n") {
  let data = Data(line.utf8)
  let message = try Message.decode(JSONValue(parsing: data), from: data)
  guard case .assistant(let assistant) = message.kind else { continue }
  print(assistant.message.content.text)
}

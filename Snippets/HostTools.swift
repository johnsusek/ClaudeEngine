// snippet.hide
import ClaudeEngine
import Foundation

func open(_ path: String) throws {}

let options = SessionOptions(workingDirectory: URL(filePath: "/tmp"))

// snippet.show
let server = HostServer(name: "app", tools: [
  HostTool(name: "show_file", description: "Shows a file to the user.", inputSchema: ["type": "object", "properties": ["path": ["type": "string"]]]) { call in
    try open(call.string("path"))
    return "Shown."
  }
])

let session = ClaudeSession(options: options, hostServers: [server])

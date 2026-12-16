import Foundation
import Subprocess
import System

/// Runs a short-lived command, such as `git`, and returns its output.
///
/// - Parameters:
///   - executable: The program to run.
///   - arguments: Its arguments.
///   - directory: The working directory.
///   - environment: Variables added to the inherited environment.
///   - input: Text for stdin.
/// - Returns: Everything the command wrote to stdout.
/// - Throws: ``EngineError/commandFailed(command:stderr:)`` on a non-zero exit, ``EngineError/subprocessFailed(_:)`` when it cannot run.
public func runCommand(_ executable: URL, _ arguments: [String], in directory: URL, environment: [String: String] = [:], input: String = "") async throws -> String {
  do {
    let result = try await run(.path(FilePath(executable.path)), arguments: Arguments(arguments), environment: .inherit.updating(environmentOverrides(environment)), workingDirectory: FilePath(directory.path), input: .string(input), output: .string(limit: 32 * 1024 * 1024), error: .string(limit: 256 * 1024))
    guard result.terminationStatus.isSuccess else { throw EngineError.commandFailed(command: ([executable.lastPathComponent] + arguments).joined(separator: " "), stderr: result.standardError.isEmpty ? result.standardOutput : result.standardError) }
    return result.standardOutput
  } catch let error as SubprocessError {
    throw EngineError.subprocessFailed(String(describing: error))
  }
}

func environmentOverrides(_ environment: [String: String]) -> [Environment.Key: String?] {
  var overrides: [Environment.Key: String?] = [:]

  for (name, value) in environment {
    guard let key = Environment.Key(rawValue: name) else { continue }
    overrides[key] = value
  }

  return overrides
}

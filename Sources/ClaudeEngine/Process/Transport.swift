import Foundation
import Subprocess
import System

/// A running CLI process with NDJSON frames on stdin and stdout.
final class Transport: Sendable {
  typealias LineHandler = @Sendable (Data) async -> Void
  typealias StderrHandler = @Sendable (String) async -> Void
  typealias ExitHandler = @Sendable (TerminationStatus?, (any Error)?) async -> Void

  private let outbox: AsyncStream<Data>.Continuation
  private let runTask: Task<Void, Never>

  private init(outbox: AsyncStream<Data>.Continuation, runTask: Task<Void, Never>) {
    self.outbox = outbox
    self.runTask = runTask
  }

  /// Starts the process and returns once it is running. Launch failures throw here;
  /// everything after launch arrives through the handlers, ending with exactly one `onExit`.
  static func launch(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL, onLine: @escaping LineHandler, onStderr: @escaping StderrHandler, onExit: @escaping ExitHandler) async throws -> Transport {
    // A write to a pipe whose reader has exited would otherwise kill the host app.
    signal(SIGPIPE, SIG_IGN)

    let (outboxStream, outbox) = AsyncStream.makeStream(of: Data.self)
    let (launchStream, launched) = AsyncThrowingStream.makeStream(of: Void.self)
    var platformOptions = PlatformOptions()
    platformOptions.teardownSequence = [.gracefulShutDown(allowedDurationToNextStep: .seconds(3))]
    let runTask = Task {
      do {
        let outcome = try await run(.path(FilePath(executable.path)), arguments: Arguments(arguments), environment: .inherit.updating(environmentOverrides(environment)), workingDirectory: FilePath(workingDirectory.path), platformOptions: platformOptions, input: .inputWriter, output: .sequence, error: .sequence) { execution in
          let writer = execution.standardInputWriter
          launched.finish()

          try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
              do {
                for await frame in outboxStream { _ = try await writer.write(Array(frame)) }
              } catch {
                // Later sends throw instead of queueing for a stdin nobody reads; stdout closing reports the exit.
                outbox.finish()
                log.error("Writing to claude's stdin failed: \(String(describing: error), privacy: .public)")
              }

              do {
                try await writer.finish()
              } catch {
                log.error("Closing claude's stdin failed: \(String(describing: error), privacy: .public)")
              }
            }

            group.addTask {
              var splitter = LineSplitter()

              for try await chunk in execution.standardError {
                for line in chunk.withUnsafeBytes({ splitter.feed($0) }) { await onStderr(String(decoding: line, as: UTF8.self)) }
              }

              if let rest = splitter.remainder { await onStderr(String(decoding: rest, as: UTF8.self)) }
            }

            var splitter = LineSplitter()

            for try await chunk in execution.standardOutput {
              for line in chunk.withUnsafeBytes({ splitter.feed($0) }) { await onLine(Data(line)) }
            }

            if let rest = splitter.remainder { await onLine(Data(rest)) }

            outbox.finish()
            try await group.waitForAll()
          }
        }
        await onExit(outcome.terminationStatus, nil)
      } catch {
        // SubprocessError has no localized description, so it would reach the user as "error 1".
        let failure = error is SubprocessError ? EngineError.subprocessFailed(String(describing: error)) : error
        launched.finish(throwing: failure)
        outbox.finish()
        await onExit(nil, failure)
      }
    }

    for try await _ in launchStream {}
    return Transport(outbox: outbox, runTask: runTask)
  }

  /// Throws `notRunning` once stdin is closed, a write to it failed or the process is gone.
  func send(_ frame: JSONValue) throws {
    guard case .enqueued = outbox.yield(try frame.encoded() + [0x0A]) else { throw EngineError.notRunning }
  }

  /// Closes stdin once queued frames are written; the CLI exits after its current turn.
  func finishInput() {
    outbox.finish()
  }

  /// Sends SIGTERM, then SIGKILL after three seconds.
  func terminate() {
    runTask.cancel()
  }

  func waitForExit() async {
    await runTask.value
  }
}

/// Splits a byte stream on newlines. Avoids `AsyncLineSequence`, which also splits
/// on U+2028 and U+2029, both legal unescaped inside JSON strings.
struct LineSplitter {
  private var pending: [UInt8] = []

  /// Bytes after the last newline, read once the stream ends.
  var remainder: [UInt8]? { pending.isEmpty ? nil : pending }

  mutating func feed(_ bytes: some Sequence<UInt8>) -> [[UInt8]] {
    var lines: [[UInt8]] = []

    for byte in bytes {
      guard byte == 0x0A else {
        pending.append(byte)
        continue
      }

      if !pending.isEmpty { lines.append(pending) }
      pending.removeAll(keepingCapacity: true)
    }

    return lines
  }
}

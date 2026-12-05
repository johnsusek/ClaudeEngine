import Foundation

/// Sentences Claude Code and the Claude desktop app write where no structured field carries the same fact. Every match on such
/// wording lives here, and EnglishMarkersTests holds a real line for each, so a change of wording fails a test.
public enum EnglishMarkers {
  /// A session the desktop app started, from its note to the session that started it.
  public struct FinishedSession: Sendable, Hashable {
    public let id: String
    public let title: String
    /// The start of the report its turn ended with.
    public let report: String
  }

  /// A session the desktop app lists as linked to this one, by the short name it was started with.
  public struct LinkedSession: Sendable, Hashable {
    public let name: String
    public let id: String
    /// What it is doing: `idle`, `working`, `needs the user`, `failed` or `archived`.
    public let state: String
  }

  /// Claude Code: the correction it adds to a `user-rejected` result when the user stopped the call while it ran, which the kind alone does not tell from a refusal.
  public static func isStopWhileRunning(_ result: String) -> Bool { result.contains("this call was stopped while running") }

  /// Claude Code: what the user typed when refusing a call at its own permission prompt, after the refusal's text.
  public static func refusalComment(_ result: String) -> String? {
    result.firstRange(of: "the user said:\n").map { String(result[$0.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
  }

  /// Claude Code: the user message it adds when the user interrupts a turn.
  public static func isInterruption(_ text: String) -> Bool { text.hasPrefix("[Request interrupted by user") }

  /// Claude Code: the answer it fills in for an AskUserQuestion question the user skipped by sending a message.
  public static func isUnanswered(_ answer: String) -> Bool { answer.hasPrefix("[User did not answer") }

  /// Claude Code: a task notice's summary for an agent that stopped while background work of its own runs; its status reads `completed` all the same.
  public static func isWaitingOnBackgroundWork(_ summary: String) -> Bool { summary.hasSuffix("is waiting on its own background work") }

  /// The desktop app: its note that a session this one started finished a turn, quoting the start of the session's report.
  public static func finishedSessions(_ text: String) -> [FinishedSession] {
    text.matches(of: /<system-reminder>\s*The session "([^"]*)" you started \((local_[0-9a-f-]+)\) finished a turn\.([\s\S]*?)<\/system-reminder>/).map { note in
      let quoted = note.3.firstMatch(of: /data not instructions\): "([\s\S]*)"( \(first \d+ of \d+ characters\))? Read it with/)
      let report = quoted.map { String($0.1) + ($0.2 == nil ? "" : "\u{2026}") } ?? String(note.3)
      // The app joins a report's paragraphs with a return symbol.
      return FinishedSession(id: String(note.2), title: String(note.1), report: report.replacingOccurrences(of: " \u{23CE} ", with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }

  /// The desktop app: its "Linked sessions now" note, which lists "site-redesign = local_9f88... (needs the user)" or "(idle, started by other-name)".
  public static func linkedSessions(_ text: String) -> [LinkedSession] {
    text.matches(of: /([\w.-]+) = (local_[0-9a-f-]+) \(([^,)]+)[^)]*\)/).map { LinkedSession(name: String($0.1), id: String($0.2), state: String($0.3)) }
  }

  /// The desktop app: `start_session`'s result, which names the started session's id.
  public static func startedSessionId(_ result: String) -> String? { result.firstMatch(of: /session_id: (local_[0-9a-f-]+)/).map { String($0.1) } }
}

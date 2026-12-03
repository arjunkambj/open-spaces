import Foundation

/// An AI tool the person has installed on this Mac and signed in to with their own plan
/// (ChatGPT or Claude). Spaces can run it to do the text work, with no API key.
///
/// A text model named for one is answered by running that tool on this Mac: `codex` or
/// `claude-code`, or with one of the tool's own models after a slash, such as
/// `claude-code/haiku` or `codex/gpt-6-luna`. The tool, not Spaces, sends the text to its
/// company. It turns no speech into text, so the transcription model still needs a key.
public enum LocalAgent: String, Sendable, CaseIterable, Identifiable {
  case codex
  case claudeCode = "claude-code"

  public var id: String { rawValue }

  /// The tool a text model name asks for, or `nil` when the name is a model asked at an API.
  public init?(model: String) {
    let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let tool = name.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
    guard let agent = LocalAgent(rawValue: tool.trimmingCharacters(in: .whitespaces)) else { return nil }
    self = agent
  }

  /// The tool's own model a text model name asks for (`haiku` in `claude-code/haiku`), or `nil`
  /// for the model the tool picks itself.
  public static func model(in name: String) -> String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let slash = trimmed.firstIndex(of: "/") else { return nil }
    let model = trimmed[trimmed.index(after: slash)...].trimmingCharacters(in: .whitespaces)
    return model.isEmpty ? nil : model
  }

  /// The tool, as people know it: "Codex", "Claude Code".
  public var name: String {
    switch self {
    case .codex: "Codex"
    case .claudeCode: "Claude Code"
    }
  }

  /// The command that runs the tool.
  public var command: String {
    switch self {
    case .codex: "codex"
    case .claudeCode: "claude"
    }
  }

  /// The company the tool sends the text to, on the person's plan.
  public var company: String {
    switch self {
    case .codex: "OpenAI"
    case .claudeCode: "Anthropic"
    }
  }
}

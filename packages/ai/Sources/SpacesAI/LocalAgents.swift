import Foundation
import SpacesDomain

/// The `LanguageModel` that answers by running an AI tool installed on this Mac (Codex or
/// Claude Code, see `LocalAgent`), signed in with the person's own plan. Spaces sends nothing
/// itself and needs no key: the tool sends the text to its company.
///
/// Each tool runs with its own tools (shell, files, web), plugins and settings turned off, in
/// an empty folder, so it only writes an answer: what it reads (a transcript, a selection) is
/// data, and must not get it to run commands or read files. A tool that cannot be locked down
/// this way is not offered. Each prompt starts the tool afresh, so it takes a few seconds more than
/// an API: about 2 seconds for Claude Code's small models, 8 or more for Codex.
public struct LocalAgentModel: LanguageModel {
  private let folder: URL
  private let home: URL

  /// - Parameters:
  ///   - folder: An empty folder the tools run in. Made when missing.
  ///   - home: The person's home folder, where the tools are looked for.
  public init(
    folder: URL,
    home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) {
    self.folder = folder
    self.home = home
  }

  public func complete(_ request: CompletionRequest) async throws -> String {
    guard let agent = LocalAgent(model: request.model) else {
      throw SpacesError.invalidInput("\(request.model) is not a tool on this Mac.")
    }
    let program = try find(agent)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      throw SpacesError.storage(error.localizedDescription)
    }
    // A dictation gets a minute; notes from a long meeting more, in step with how much there is.
    let size = Double(request.system.count + request.user.count)
    let limit = min(900, 60 + size / 100)
    let call = try call(for: agent, request: request)
    defer { call.cleanup() }
    let result = try await LocalAgentModel.run(
      program,
      arguments: call.arguments,
      input: call.input,
      folder: folder,
      environment: environment(program),
      limit: .seconds(limit),
      agent: agent
    )
    let text = try call.answer(result)
    return request.jsonSchema == nil ? text : try LocalAgentModel.json(in: text, agent: agent)
  }

  // MARK: - Each tool

  /// How to ask one tool one prompt, and how to read its answer.
  private struct Call {
    var arguments: [String]
    /// What to write to the tool's input, or `nil` for none.
    var input: String?
    var answer: (Output) throws -> String
    var cleanup: () -> Void = {}
  }

  private func call(for agent: LocalAgent, request: CompletionRequest) throws -> Call {
    let model = LocalAgent.model(in: request.model)
    switch agent {
    case .codex: return try codex(request, model: model)
    case .claudeCode: return claudeCode(request, model: model)
    }
  }

  /// `codex exec`: no saved session, no user settings, no shell, web search, images, plugins
  /// or helpers, a sandbox that cannot write or go online, and the prompt read from its input.
  /// Its answer and its errors come as one JSON event per line.
  private func codex(_ request: CompletionRequest, model: String?) throws -> Call {
    var arguments = [
      "exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules",
      "--sandbox", "read-only", "--color", "never", "--json", "--config", "web_search=\"disabled\"",
    ]
    for feature in [
      "shell_tool", "unified_exec", "view_image", "image_generation", "multi_agent", "plugins",
      "tool_suggest", "sleep_tool",
    ] {
      arguments += ["--disable", feature]
    }
    if let model { arguments += ["--model", model] }
    // Codex's models take no less than `low`.
    if let effort = request.effort {
      arguments += ["--config", "model_reasoning_effort=\(toml(effort == .none ? "low" : effort.rawValue))"]
    }
    if !request.system.isEmpty {
      arguments += ["--config", "developer_instructions=\(toml(request.system))"]
    }
    var schemaFile: URL?
    if let schema = request.jsonSchema {
      let file = folder.appendingPathComponent("schema-\(UUID().uuidString).json")
      do {
        try Data(schema.utf8).write(to: file)
      } catch {
        throw SpacesError.storage(error.localizedDescription)
      }
      arguments += ["--output-schema", file.path]
      schemaFile = file
    }
    arguments.append("-")
    return Call(
      arguments: arguments,
      input: request.user,
      answer: { output in
        var answer: String?
        // A turn that failed has no answer. A plain error (a dropped connection Codex got past)
        // counts only when no answer came.
        var failed: String?
        var lastError: String?
        for line in output.text.split(whereSeparator: \.isNewline) {
          guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
          else { continue }
          switch event["type"] as? String {
          case "item.completed":
            if let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message",
              let text = item["text"] as? String
            {
              answer = text
            }
          case "error":
            lastError = LocalAgentModel.message(event["message"]) ?? lastError
          case "turn.failed":
            failed =
              LocalAgentModel.message((event["error"] as? [String: Any])?["message"]) ?? "the turn failed"
          default: break
          }
        }
        if let failure = failed ?? (answer == nil ? lastError : nil) {
          throw SpacesError.localAgent(.codex, LocalAgentModel.reason(failure))
        }
        guard let answer, output.status == 0 else { throw output.failed(.codex) }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
      },
      cleanup: { if let schemaFile { try? FileManager.default.removeItem(at: schemaFile) } }
    )
  }

  /// `claude -p`: no tools, plugins or settings, no saved session, and Spaces' instructions in
  /// place of its own. The prompt is read from its input. Its answer comes as one JSON object.
  private func claudeCode(_ request: CompletionRequest, model: String?) -> Call {
    var arguments = [
      "--print", "--output-format", "json", "--tools", "", "--strict-mcp-config",
      "--setting-sources", "", "--disable-slash-commands", "--no-session-persistence",
      "--system-prompt", request.system.isEmpty ? "Answer the request." : request.system,
    ]
    if let model { arguments += ["--model", model] }
    if let effort = request.effort { arguments += ["--effort", effort == .none ? "low" : effort.rawValue] }
    if let schema = request.jsonSchema { arguments += ["--json-schema", schema] }
    let structured = request.jsonSchema != nil
    return Call(
      arguments: arguments,
      input: request.user,
      answer: { output in
        guard let reply = try? JSONSerialization.jsonObject(with: Data(output.text.utf8)) as? [String: Any]
        else { throw output.failed(.claudeCode) }
        let result = reply["result"] as? String
        if reply["is_error"] as? Bool == true {
          throw SpacesError.localAgent(.claudeCode, LocalAgentModel.reason(result ?? output.errors))
        }
        if structured, let object = reply["structured_output"] as? [String: Any],
          let data = try? JSONSerialization.data(withJSONObject: object)
        {
          return String(decoding: data, as: UTF8.self)
        }
        guard let result else { throw output.failed(.claudeCode) }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
      }
    )
  }

  // MARK: - Finding and running the tool

  /// Apps opened from the Finder get a short `PATH`, so the tool is also looked for where its
  /// installers put it.
  private var folders: [URL] {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    let fromPath = path.split(separator: ":").map { URL(fileURLWithPath: String($0), isDirectory: true) }
    let usual = [
      ".local/bin", ".claude/local", ".codex/bin", ".npm-global/bin", ".bun/bin",
      ".volta/bin",
    ].map { home.appendingPathComponent($0, isDirectory: true) }
    let system = ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    return fromPath + usual + system
  }

  private func find(_ agent: LocalAgent) throws -> URL {
    for folder in folders {
      let file = folder.appendingPathComponent(agent.command)
      if FileManager.default.isExecutableFile(atPath: file.path) { return file }
    }
    throw SpacesError.localAgent(
      agent,
      "it is not installed on this Mac. Install \(agent.name), sign in to it, then try again."
    )
  }

  /// The app's own environment, with the tool's folder and the usual ones on `PATH`, so a tool
  /// written in Node finds `node`.
  private func environment(_ program: URL) -> [String: String] {
    var environment = ProcessInfo.processInfo.environment
    let folders = [program.deletingLastPathComponent()] + folders
    var seen: Set<String> = []
    environment["PATH"] = folders.map(\.path).filter { seen.insert($0).inserted }.joined(separator: ":")
    return environment
  }

  /// What a tool wrote, and how it ended.
  struct Output: Sendable {
    var status: Int32
    var text: String
    var errors: String

    /// The error for a tool that ended without a usable answer.
    func failed(_ agent: LocalAgent) -> SpacesError {
      let detail = errors.isEmpty ? text : errors
      return .localAgent(agent, LocalAgentModel.reason(detail, status: status))
    }
  }

  /// Runs `program` in `folder`, writes `input` to it, and waits for it to end. Stops it when
  /// it takes longer than `limit`, or when the task is cancelled.
  static func run(
    _ program: URL,
    arguments: [String],
    input: String?,
    folder: URL,
    environment: [String: String],
    limit: Duration,
    agent: LocalAgent
  ) async throws -> Output {
    let process = Process()
    process.executableURL = program
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.environment = environment
    let stdin = Pipe()
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = stderr
    let ended = AsyncStream<Int32> { continuation in
      process.terminationHandler = { process in
        continuation.yield(process.terminationStatus)
        continuation.finish()
      }
    }
    do {
      try process.run()
    } catch {
      throw SpacesError.localAgent(agent, "it could not be started (\(error.localizedDescription)).")
    }
    let running = Running(process)
    let writer = stdin.fileHandleForWriting
    let reader = stdout.fileHandleForReading
    let errorReader = stderr.fileHandleForReading
    // A tool that ends before reading all its input must not stop the app with SIGPIPE; the
    // write fails instead, and the tool's own error says more.
    _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
    let data = Data((input ?? "").utf8)
    DispatchQueue.global().async {
      try? writer.write(contentsOf: data)
      try? writer.close()
    }
    async let text = drain(reader)
    async let errors = drain(errorReader)
    let timer = Task {
      try await Task.sleep(for: limit)
      running.stop(timedOut: true)
    }
    let status = await withTaskCancellationHandler {
      var status: Int32 = -1
      for await code in ended { status = code }
      return status
    } onCancel: {
      running.stop(timedOut: false)
    }
    timer.cancel()
    let output = Output(status: status, text: await text, errors: await errors)
    try Task.checkCancellation()
    if running.timedOut { throw SpacesError.localAgent(agent, "it did not answer in time.") }
    return output
  }

  /// Reads everything a pipe gets until the tool closes it, off the app's own threads.
  private static func drain(_ handle: FileHandle) async -> String {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        let data = (try? handle.readToEnd()) ?? Data()
        continuation.resume(returning: String(decoding: data, as: UTF8.self))
      }
    }
  }

  /// A running tool, which a timer or a cancelled task may stop from another thread.
  private final class Running: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var stoppedForTime = false

    init(_ process: Process) { self.process = process }

    var timedOut: Bool { lock.withLock { stoppedForTime } }

    /// Asks the tool to stop, and ends it outright when it is still running a few seconds later.
    func stop(timedOut: Bool) {
      lock.withLock { if timedOut { stoppedForTime = true } }
      guard process.isRunning else { return }
      process.terminate()
      let process = process
      DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
    }
  }

  // MARK: - Reading answers

  /// An error message from Codex. When it holds the API's own error as JSON, the message inside.
  static func message(_ value: Any?) -> String? {
    guard let text = value as? String else { return nil }
    guard let inner = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      let message = (inner["error"] as? [String: Any])?["message"] as? String ?? inner["message"] as? String
    else { return text }
    return message
  }

  /// The last line a tool wrote about what went wrong, short enough to show.
  static func reason(_ detail: String, status: Int32? = nil) -> String {
    let line =
      detail.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .last { !$0.isEmpty } ?? ""
    let text = line.count > 300 ? String(line.prefix(300)) + "…" : line
    if text.isEmpty {
      return status.map { "it stopped with error code \($0)." } ?? "it gave no answer."
    }
    return text.hasSuffix(".") ? text : text + "."
  }

  /// Makes sure `text` is one JSON object, cutting it out of a code fence or a sentence.
  private static func json(in text: String, agent: LocalAgent) throws -> String {
    func isObject(_ candidate: Substring) -> Bool {
      (try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) is [String: Any]
    }
    if isObject(text[...]) { return text }
    if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
      isObject(text[start...end])
    {
      return String(text[start...end])
    }
    throw SpacesError.localAgent(agent, "its answer was not in the format the app asked for.")
  }
}

/// `value` as a TOML string, for Codex's `--config key=value`.
private func toml(_ value: String) -> String {
  var out = "\""
  for scalar in value.unicodeScalars {
    switch scalar {
    case "\\": out += "\\\\"
    case "\"": out += "\\\""
    case "\n": out += "\\n"
    case "\r": out += "\\r"
    case "\t": out += "\\t"
    case _ where scalar.value < 0x20 || scalar.value == 0x7F:
      out += String(format: "\\u%04X", scalar.value)
    default: out.unicodeScalars.append(scalar)
    }
  }
  return out + "\""
}

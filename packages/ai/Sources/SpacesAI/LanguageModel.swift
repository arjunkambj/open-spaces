import Foundation
import SpacesDomain

/// The `LanguageModel` that asks `chat/completions`.
///
/// Chat completions is used rather than OpenAI's newer endpoint because every
/// OpenAI-compatible server speaks it. The instructions go in a `system`
/// message for the same reason: OpenAI's newer models read it as their
/// `developer` message, and other servers know no other name.
///
/// `temperature` and `reasoning_effort` are sent only as long as the model takes them: some
/// models refuse a temperature, and some refuse the lowest effort.
/// When the server refuses it, the request is sent once more without it, and later requests
/// to that model leave it out from the start.
///
/// xAI and Gemini speak the same API, so their text models are asked through this too, with
/// their own `path` and their own words for effort (`effort`).
///
/// With `priority`, a company's own API (OpenAI itself, Google, xAI) is asked for its priority
/// tier (`service_tier`): it costs more and answers about twice as fast, and someone is
/// waiting. A server of the person's own is never asked for it. A server that refuses it is
/// asked again without it.
struct OpenAILanguageModel: LanguageModel {
  let client: Client
  /// The endpoint under the API folder.
  var path = "chat/completions"
  /// The `reasoning_effort` to send for a model and an effort, or `nil` to send none.
  var effort: @Sendable (_ model: String, _ effort: CompletionRequest.Effort) -> String? = { $1.rawValue }
  /// Whether to ask a company's own API for its priority tier.
  var priority = false

  func prepare(for model: String) async { await client.prepare() }

  func complete(_ request: CompletionRequest) async throws -> String {
    let format = try request.jsonSchema.map(OpenAILanguageModel.format)
    // Cleaning up a dictation should give up after about half a minute. Notes from a long
    // meeting get more time, in step with how much there is to read.
    let size = Double(request.system.count + request.user.count)
    let budget = min(300, 30 + size / 150 + (format == nil ? 0 : 30))
    // Nothing arrives until the whole answer is ready, so silence on the line is normal, and
    // how long it lasts depends on how much the model has to write. Tidying a dictation
    // (asked for with no thinking) is quick: a few words come back in about a second. When
    // nothing has come after a few seconds, the request is sent once more over a new
    // connection. Anything else (a command, meeting notes) gets most of the allowance first,
    // and so does a server of the person's own: a model on their own machine is slower, and
    // asking it twice only makes it slower still.
    // Some companies' models cannot skip thinking: asked for none, they get the least they
    // take (`low`, `minimal`). Those are given the longer wait.
    let effortWord = request.effort.flatMap { effort(request.model, $0) }
    let skipsThinking = effortWord == nil || effortWord == CompletionRequest.Effort.none.rawValue
    let quick =
      request.effort == CompletionRequest.Effort.none && skipsThinking
      ? await client.isHosted() : false
    let fast = priority ? await client.isHosted() : false
    let path = path
    let wait = quick ? min(budget * 0.4, 3 + Double(request.user.count) / 250) : budget * 0.6

    let data = try await client.send(
      scope: request.model,
      optional: ["temperature", "reasoning_effort", "service_tier"],
      budget: budget
    ) { leftOut in
      var messages: [[String: String]] = []
      if !request.system.isEmpty { messages.append(["role": "system", "content": request.system]) }
      messages.append(["role": "user", "content": request.user])
      var body: [String: Any] = ["model": request.model, "messages": messages]
      if let temperature = request.temperature, !leftOut.contains("temperature") {
        body["temperature"] = temperature
      }
      if let effortWord, !leftOut.contains("reasoning_effort") { body["reasoning_effort"] = effortWord }
      if fast, !leftOut.contains("service_tier") { body["service_tier"] = "priority" }
      if let format { body["response_format"] = format.value }
      guard let json = try? JSONSerialization.data(withJSONObject: body) else {
        throw SpacesError.invalidResponse("the request could not be written")
      }
      return Client.Call(method: "POST", path: path, body: .json(json), wait: wait)
    }

    let text = try OpenAILanguageModel.text(in: data)
    return format == nil ? text : try OpenAILanguageModel.json(in: text)
  }

  /// A JSON value that may cross into the task that builds the request.
  private struct Format: @unchecked Sendable {
    let value: [String: Any]
  }

  /// Structured outputs: with `strict` the reply always matches the schema.
  private static func format(_ schema: String) throws -> Format {
    guard let object = try? JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any] else {
      throw SpacesError.invalidResponse("the reply format the app asked for is not valid JSON")
    }
    // The API wants a name: letters, digits, dashes and underscores, at most 64.
    let title = (object["title"] as? String ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    return Format(value: [
      "type": "json_schema",
      "json_schema": [
        "name": title.isEmpty ? "reply" : String(title.prefix(64)), "strict": true, "schema": object,
      ],
    ])
  }

  private static func text(in data: Data) throws -> String {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let choice = (json["choices"] as? [[String: Any]])?.first,
      let message = choice["message"] as? [String: Any]
    else { throw SpacesError.invalidResponse("the answer was missing") }

    var text: String?
    if let content = message["content"] as? String {
      text = content
    } else if let parts = message["content"] as? [[String: Any]] {
      // Some servers send the answer in pieces.
      text = parts.compactMap { $0["text"] as? String }.joined()
    }
    if let refusal = message["refusal"] as? String, !refusal.isEmpty, (text ?? "").isEmpty {
      throw SpacesError.invalidResponse("the model declined to answer")
    }
    switch choice["finish_reason"] as? String {
    case "length": throw SpacesError.invalidResponse("the answer was cut off because it was too long")
    case "content_filter": throw SpacesError.invalidResponse("the answer was held back by a content filter")
    default: break
    }
    guard let text else { throw SpacesError.invalidResponse("the answer was empty") }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Makes sure `text` is one JSON object. Local models like to wrap it in a code fence or a
  /// sentence, so the object is cut out of whatever surrounds it.
  private static func json(in text: String) throws -> String {
    func isObject(_ candidate: Substring) -> Bool {
      (try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) is [String: Any]
    }
    if isObject(text[...]) { return text }
    if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
      isObject(text[start...end])
    {
      return String(text[start...end])
    }
    throw SpacesError.invalidResponse("the answer was not in the format the app asked for")
  }
}

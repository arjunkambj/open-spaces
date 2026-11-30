import Foundation
import SpacesDomain

/// The user's xAI account, for Grok models.
///
/// Talks to xAI's own API at `https://api.x.ai/v1`, always: the custom server address in
/// Settings never applies here. The key is the one saved for `api.x.ai`, read again for every
/// request. Without one, every call throws before anything is sent.
///
/// xAI does both jobs: `grok-voice-transcribe-…` turns speech into text (from a file, or while
/// the person speaks), and the Grok text models tidy dictations and write meeting notes.
///
/// Every call throws `SpacesError.provider(.xAI, …)`, or `CancellationError` when its task is
/// cancelled.
public struct XAI: Sendable {
  private let client: Client

  /// - Parameter secrets: Where the key is read from, on every request.
  public init(secrets: any SecretStore) {
    client = Client(secrets: secrets, dialect: .bearer) { APIServer.xAI.root.absoluteString }
  }

  /// Answers prompts with the Grok model named in each request, on xAI's priority tier.
  public var languageModel: any LanguageModel {
    XAILanguageModel(model: OpenAILanguageModel(client: client, effort: XAI.effort, priority: true))
  }

  /// Turns audio files into text.
  public var transcriber: any Transcriber { XAITranscriber(client: client) }

  /// Turns sound into text while it is being recorded.
  public var liveTranscriber: any LiveTranscriber {
    StreamingTranscriber(client: client, plan: XAI.plan)
  }

  /// Asks xAI whether `key` works, without storing it.
  public func check(key: String) async throws {
    try await client.check(key: key, path: "models", for: .xAI)
  }

  /// The `reasoning_effort` to send. Only `grok-4.3` can skip thinking (`none`); the other
  /// thinking models refuse it, so they get their least, `low`. Models that never think get none.
  static func effort(model: String, effort: CompletionRequest.Effort) -> String? {
    let name = model.lowercased()
    if name.contains("non-reasoning") { return nil }
    if effort == .none, !name.hasPrefix("grok-4.3") { return "low" }
    return effort.rawValue
  }

  /// Languages xAI can write numbers, dates and money for in their written form.
  static let formatted: Set<String> = ["ar", "de", "en", "es", "fr", "ja", "pt", "ru", "sv", "vi", "zh"]

  /// xAI takes at most 100 words to prefer, each at most 50 characters.
  static func keyterms(_ vocabulary: [String]) -> [String] {
    Hints.words(vocabulary).filter { $0.count <= 50 }
  }

  /// The streaming session for a request: `wss://api.x.ai/v1/stt`, set up in the query.
  static func plan(_ request: LiveTranscriptionRequest) -> StreamPlan? {
    let words = keyterms(request.vocabulary)
    let language = Spoken.code(request.language)
    var query = [
      URLQueryItem(name: "model", value: request.model),
      URLQueryItem(name: "encoding", value: "pcm"),
      URLQueryItem(name: "sample_rate", value: String(Int(StreamingTranscriber.sampleRate))),
      URLQueryItem(name: "interim_results", value: "true"),
    ]
    if let language {
      query.append(URLQueryItem(name: "language", value: language))
      if formatted.contains(language) { query.append(URLQueryItem(name: "format", value: "true")) }
    }
    query += words.map { URLQueryItem(name: "keyterm", value: $0) }
    return StreamPlan(
      path: "stt",
      query: query,
      sound: { .data($0) },
      end: [#"{"type":"audio.done"}"#],
      read: readStream,
      words: words,
      language: Spoken.asked(request.language)
    )
  }

  private static func readStream(_ text: String) -> [StreamEvent] {
    guard let json = jsonObject(text), let type = json["type"] as? String else { return [] }
    switch type {
    case "transcript.created":
      return [.ready]
    case "transcript.partial":
      let text = json["text"] as? String ?? ""
      return [json["is_final"] as? Bool == true ? .settled(text) : .interim(text)]
    case "transcript.done":
      return [.done(json["text"] as? String)]
    case "error":
      return [.failed]
    default:
      return []
    }
  }
}

/// The language model, with errors worded for xAI.
private struct XAILanguageModel: LanguageModel {
  let model: OpenAILanguageModel

  func complete(_ request: CompletionRequest) async throws -> String {
    try await worded(.xAI) { try await model.complete(request) }
  }

  func prepare(for model: String) async { await self.model.prepare(for: model) }
}

/// The `Transcriber` that uploads audio to xAI's `stt` endpoint.
///
/// The words to prefer go in `keyterm`, one field each. With a language, numbers and money come
/// back written as people write them ("$100"). Each word comes back with its time, so the reply
/// is cut into timed pieces at the ends of sentences and at pauses.
struct XAITranscriber: Transcriber {
  let client: Client

  func prepare() async { await client.prepare() }

  func transcribe(_ request: TranscriptionRequest) async throws -> Transcript {
    try await worded(.xAI) {
      let size = try Upload.size(of: request.audio)
      guard size > 0 else { return Transcript(text: "", language: request.language) }
      let words = XAI.keyterms(request.vocabulary)
      let language = Spoken.code(request.language)
      let limits = OpenAITranscriber.limits(bytes: size, openAI: true)
      let model = request.model

      let data = try await client.send(
        scope: "\(model) \(language ?? "")",
        optional: ["model", "language", "format", "keyterm"],
        budget: limits.budget
      ) { leftOut in
        var fields: [(name: String, value: String)] = [("model", model)]
        if let language {
          fields.append(("language", language))
          if XAI.formatted.contains(language) { fields.append(("format", "true")) }
        }
        fields += words.map { ("keyterm", $0) }
        fields.removeAll { leftOut.contains($0.name) }
        // `Upload` puts the file last, where xAI wants it.
        let upload = try Upload.write(fields: fields, audio: request.audio)
        return Client.Call(
          method: "POST",
          path: "stt",
          body: .file(upload.file, contentType: upload.contentType),
          wait: limits.wait
        )
      }

      guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let text = json["text"] as? String
      else { throw SpacesError.invalidResponse("the transcript was missing") }
      var transcript = Transcript(
        text: text.trimmingCharacters(in: .whitespacesAndNewlines),
        segments: TimedWords.segments(json["words"] as? [[String: Any]] ?? []),
        language: Spoken.heard(json["language"] as? String, asked: request.language)
      )
      if Silence.isNoise(transcript.text) || Silence.isEcho(transcript.text, of: words) {
        transcript.text = ""
      }
      if Silence.isStockPhrase(transcript.text), Silence.isQuiet(request.audio) == true {
        transcript.text = ""
      }
      if transcript.text.isEmpty { transcript.segments = [] }
      return transcript
    }
  }
}

/// Timed words joined into timed pieces of a sentence or so.
enum TimedWords {
  /// A pause this long between two words starts a new piece.
  static let pause: TimeInterval = 1

  /// `words`: `{"text", "start", "end"}` objects, in order. Times are seconds.
  static func segments(_ words: [[String: Any]]) -> [Transcript.Segment] {
    var pieces: [Transcript.Segment] = []
    var current: Transcript.Segment?
    for word in words {
      guard let text = (word["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !text.isEmpty, let start = (word["start"] as? NSNumber)?.doubleValue,
        let end = (word["end"] as? NSNumber)?.doubleValue, start.isFinite, end.isFinite
      else { continue }
      let from = max(0, start)
      let to = max(from, end)
      if var piece = current, from - piece.end < pause {
        piece.text += " " + text
        piece.end = to
        current = piece
      } else {
        if let piece = current { pieces.append(piece) }
        current = Transcript.Segment(start: from, end: to, text: text)
      }
      if let last = text.last, ".?!".contains(last), let piece = current {
        pieces.append(piece)
        current = nil
      }
    }
    if let piece = current { pieces.append(piece) }
    return pieces
  }
}

/// The spoken language as the companies' speech models want it.
enum Spoken {
  /// The code, trimmed and in lower case, or `nil` to detect it. The app lists Norwegian as
  /// "nb" (Bokmål); the models know it as "no".
  static func code(_ language: String?) -> String? {
    guard let code = language?.trimmingCharacters(in: .whitespaces).lowercased(), !code.isEmpty else {
      return nil
    }
    return code == "nb" ? "no" : code
  }

  /// The language the person chose, trimmed and in lower case, or `nil` when it is detected.
  static func asked(_ language: String?) -> String? {
    guard let code = language?.trimmingCharacters(in: .whitespaces).lowercased(), !code.isEmpty else {
      return nil
    }
    return code
  }

  /// The language a reply names, as the app lists it, or the one asked for when it names none.
  static func heard(_ language: String?, asked: String?) -> String? {
    let asked = Spoken.asked(asked)
    guard let heard = Spoken.asked(language) else { return asked }
    return heard == "no" && asked == "nb" ? "nb" : heard
  }
}

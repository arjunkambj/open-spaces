import Foundation
import SpacesDomain

/// The user's Google account, for Gemini models.
///
/// Talks to Google's own Gemini API at `https://generativelanguage.googleapis.com`, always: the
/// custom server address in Settings never applies here. The key is the one saved for that
/// host, read again for every request. Without one, every call throws before anything is sent.
///
/// Google does both jobs: `gemini-3.5-transcribe` turns speech into text (from a file, or, as
/// `gemini-3.5-transcribe-live`, while the person speaks), and the other Gemini models tidy
/// dictations and write meeting notes, through Google's OpenAI-style endpoint.
///
/// Every call throws `SpacesError.provider(.gemini, …)`, or `CancellationError` when its task is
/// cancelled.
public struct Gemini: Sendable {
  /// Google's OpenAI-style endpoints, which take the key as `Authorization: Bearer`.
  private let compatible: Client
  /// Google's own endpoints, which take it as `x-goog-api-key`.
  private let native: Client

  /// - Parameter secrets: Where the key is read from, on every request.
  public init(secrets: any SecretStore) {
    compatible = Client(secrets: secrets, dialect: .bearer) { APIServer.gemini.root.absoluteString }
    native = Client(secrets: secrets, dialect: .google) { APIServer.gemini.root.absoluteString }
  }

  /// Answers prompts with the Gemini model named in each request, on Google's priority tier.
  public var languageModel: any LanguageModel {
    GeminiLanguageModel(
      model: OpenAILanguageModel(
        client: compatible,
        path: "openai/chat/completions",
        effort: Gemini.effort,
        priority: true
      )
    )
  }

  /// Turns audio files into text.
  public var transcriber: any Transcriber { GeminiTranscriber(client: native) }

  /// Turns sound into text while it is being recorded, with the live model.
  public var liveTranscriber: any LiveTranscriber {
    StreamingTranscriber(client: native, plan: Gemini.plan)
  }

  /// Asks Google whether `key` works, without storing it.
  public func check(key: String) async throws {
    try await compatible.check(key: key, path: "openai/models", for: .gemini)
  }

  /// The `reasoning_effort` to send. Gemini 2.5 can skip thinking (`none`), Gemini 3 through 3.6
  /// take `minimal`, and Gemini 3.7+ and 4 require at least `low`.
  static func effort(model: String, effort: CompletionRequest.Effort) -> String? {
    guard effort == .none else { return effort.rawValue }
    let name = model.lowercased()
    if name.hasPrefix("gemini-2.5") { return "none" }
    if name.hasPrefix("gemini-3.0") || name.hasPrefix("gemini-3-")
      || name.hasPrefix("gemini-3.1") || name.hasPrefix("gemini-3.5")
      || name.hasPrefix("gemini-3.6")
    {
      return "minimal"
    }
    return "low"
  }

  static let liveSuffix = "-live"

  /// The model to send a file to: the live model takes no files, so its sibling stands in.
  /// Any other name is sent as the person wrote it.
  static func fileModel(for name: String) -> String {
    name.lowercased().hasSuffix(liveSuffix) ? String(name.dropLast(liveSuffix.count)) : name
  }

  /// The model that listens while the person speaks: the live sibling of the one named.
  static func liveModel(for name: String) -> String {
    fileModel(for: name) + liveSuffix
  }

  /// Google takes up to 1,000 words to prefer, but works best with up to 100.
  static func vocabulary(_ words: [String]) -> [String] { Hints.words(words) }

  /// The streaming session for a request: Google's Live API, with the turn started and ended by
  /// the app (the person holds the key for as long as they speak), not by listening for pauses.
  static func plan(_ request: LiveTranscriptionRequest) -> StreamPlan? {
    let words = vocabulary(request.vocabulary)
    var transcription: [String: Any] = [:]
    if let language = Spoken.code(request.language) { transcription["languageCodes"] = [language] }
    if !words.isEmpty { transcription["customVocabulary"] = words }
    let setup: [String: Any] = [
      "setup": [
        "model": "models/\(liveModel(for: request.model))",
        "generationConfig": ["responseModalities": ["TEXT"]],
        "realtimeInputConfig": ["automaticActivityDetection": ["disabled": true]],
        "inputAudioTranscription": transcription,
      ]
    ]
    let mimeType = "audio/pcm;rate=\(Int(StreamingTranscriber.sampleRate))"
    return StreamPlan(
      path: "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent",
      opening: [jsonText(setup)],
      start: [#"{"realtimeInput":{"activityStart":{}}}"#],
      sound: { sound in
        .string(
          jsonText(["realtimeInput": ["audio": ["data": sound.base64EncodedString(), "mimeType": mimeType]]])
        )
      },
      end: [#"{"realtimeInput":{"activityEnd":{}}}"#],
      read: readStream,
      words: words,
      language: Spoken.asked(request.language)
    )
  }

  private static func readStream(_ text: String) -> [StreamEvent] {
    guard let json = jsonObject(text) else { return [] }
    if json["setupComplete"] != nil { return [.ready] }
    if json["error"] != nil || json["goAway"] != nil { return [.failed] }
    guard let content = json["serverContent"] as? [String: Any] else { return [] }
    var events: [StreamEvent] = []
    if let interim = (content["interimInputTranscription"] as? [String: Any])?["text"] as? String {
      events.append(.interim(interim))
    }
    if let settled = content["inputTranscription"] as? [String: Any] {
      // A turn that holds no words comes with no text at all.
      events.append(.settled(settled["text"] as? String ?? ""))
    }
    if content["turnComplete"] as? Bool == true || content["generationComplete"] as? Bool == true {
      events.append(.done(nil))
    }
    return events
  }
}

/// The language model, with errors worded for Google.
private struct GeminiLanguageModel: LanguageModel {
  let model: OpenAILanguageModel

  func complete(_ request: CompletionRequest) async throws -> String {
    try await worded(.gemini) { try await model.complete(request) }
  }

  func prepare(for model: String) async { await self.model.prepare(for: model) }
}

/// The `Transcriber` that sends audio to `gemini-3.5-transcribe` with `generateContent`.
///
/// The audio travels inside the request, so a file may be at most `largestFile`. The words to
/// prefer go in `customVocabulary` and the language in `languageCodes`. No timed pieces are
/// asked for: Google says asking for them makes the text less accurate, and they cannot be
/// combined with the words to prefer.
struct GeminiTranscriber: Transcriber {
  let client: Client

  /// Google's limit on one request, audio included, is 20 MB. Base64 makes the audio a third
  /// larger, so a file may be about 14 MB: over an hour of speech as the app records it.
  static let largestFile = 14 * 1_024 * 1_024

  func prepare() async { await client.prepare() }

  func transcribe(_ request: TranscriptionRequest) async throws -> Transcript {
    try await worded(.gemini) {
      let size = try Upload.size(of: request.audio)
      guard size > 0 else { return Transcript(text: "", language: request.language) }
      guard size <= GeminiTranscriber.largestFile else {
        let megabytes = Int((Double(size) / 1_048_576).rounded(.up))
        throw SpacesError.server(
          status: 413,
          message: "This recording is \(megabytes) MB. Gemini takes audio up to 14 MB in one request."
        )
      }
      guard let audio = try? Data(contentsOf: request.audio) else {
        throw SpacesError.storage("the recording could not be read")
      }
      let encoded = audio.base64EncodedString()
      let words = Gemini.vocabulary(request.vocabulary)
      let language = Spoken.code(request.language)
      let model = Gemini.fileModel(for: request.model)
      let mimeType = GeminiTranscriber.mimeType(request.audio.pathExtension)
      let limits = OpenAITranscriber.limits(bytes: encoded.utf8.count, openAI: true)

      let data = try await client.send(
        scope: "\(model) \(language ?? "")",
        // Lower case: Google names a field it does not know in its own case, and the match is
        // made on the lower-cased answer.
        optional: ["languagecodes", "customvocabulary"],
        budget: limits.budget
      ) { leftOut in
        var config: [String: Any] = [:]
        if let language, !leftOut.contains("languagecodes") { config["languageCodes"] = [language] }
        if !words.isEmpty, !leftOut.contains("customvocabulary") { config["customVocabulary"] = words }
        var body: [String: Any] = [
          "contents": [["role": "user", "parts": [["inlineData": ["mimeType": mimeType, "data": encoded]]]]]
        ]
        if !config.isEmpty { body["generationConfig"] = ["audioTranscriptionConfig": config] }
        guard let json = try? JSONSerialization.data(withJSONObject: body) else {
          throw SpacesError.invalidResponse("the request could not be written")
        }
        return Client.Call(
          method: "POST",
          path: "models/\(model):generateContent",
          body: .json(json),
          wait: limits.wait
        )
      }

      var text = try GeminiTranscriber.text(in: data)
      if Silence.isNoise(text) || Silence.isEcho(text, of: words) { text = "" }
      if Silence.isStockPhrase(text), Silence.isQuiet(request.audio) == true { text = "" }
      return Transcript(text: text, language: Spoken.asked(request.language))
    }
  }

  /// The type Google is told the audio has. The app records AAC in `.m4a`, an MP4 file.
  static func mimeType(_ ending: String) -> String {
    switch ending.lowercased() {
    case "m4a", "mp4": "audio/mp4"
    case "wav": "audio/wav"
    case "mp3", "mpga", "mpeg": "audio/mp3"
    case "flac": "audio/flac"
    case "ogg", "oga": "audio/ogg"
    case "aiff", "aif": "audio/aiff"
    default: "audio/aac"
    }
  }

  /// The transcript in a `generateContent` reply: the text of every part of the first answer.
  static func text(in data: Data) throws -> String {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw SpacesError.invalidResponse("the transcript was missing")
    }
    if let reason = (json["promptFeedback"] as? [String: Any])?["blockReason"] as? String {
      throw SpacesError.invalidResponse("the audio was held back (\(reason.lowercased()))")
    }
    guard let candidate = (json["candidates"] as? [[String: Any]])?.first else {
      throw SpacesError.invalidResponse("the transcript was missing")
    }
    if let finish = candidate["finishReason"] as? String, !["STOP", "MAX_TOKENS"].contains(finish) {
      throw SpacesError.invalidResponse("the transcript was held back (\(finish.lowercased()))")
    }
    let parts = (candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
    let pieces = parts.compactMap { part -> String? in
      if let heard = part["audioTranscription"] as? [String: Any] {
        if let text = heard["text"] as? String { return text }
        let words = (heard["words"] as? [[String: Any]] ?? []).compactMap { $0["word"] as? String }
        return words.isEmpty ? nil : words.joined(separator: " ")
      }
      return part["text"] as? String
    }
    return pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
      .joined(separator: " ")
  }
}

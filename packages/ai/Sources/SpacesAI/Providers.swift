import Foundation
import SpacesDomain

// The pieces that send each request to the company whose model it names (see `AIProvider`).

/// Runs `work` and words any `SpacesError` it throws for `provider`'s own API.
func worded<T>(_ provider: AIProvider, _ work: () async throws -> T) async throws -> T {
  do {
    return try await work()
  } catch let error as SpacesError {
    if case .provider = error { throw error }
    throw SpacesError.provider(provider, error)
  }
}

extension Client {
  /// Asks a company's own API whether `key` works, without storing it, by listing its models:
  /// a free call that needs a working key. Throws `SpacesError.provider(provider, …)`.
  func check(key: String, path: String, for provider: AIProvider) async throws {
    try await worded(provider) {
      let reply = try await send(key: .given(key), budget: 20) { _ in
        Client.Call(method: "GET", path: path, wait: 6)
      }
      // A sign-in page from a hotel network also answers "200 OK", so make sure this is the API talking.
      guard (try? JSONSerialization.jsonObject(with: reply)) is [String: Any] else {
        throw SpacesError.invalidResponse("the server did not answer like \(provider.company)")
      }
    }
  }
}

/// Sends each prompt to the company whose model it names: Claude to Anthropic, Grok to xAI,
/// Gemini to Google, any other to the OpenAI server the settings name. A tool on this Mac
/// (`codex`, `claude-code`, see `LocalAgent`) goes to `agents`.
public struct ModelRouter: LanguageModel {
  private let openAI: any LanguageModel
  private let anthropic: any LanguageModel
  private let xAI: any LanguageModel
  private let gemini: any LanguageModel
  private let agents: any LanguageModel

  public init(
    openAI: any LanguageModel,
    anthropic: any LanguageModel,
    xAI: any LanguageModel,
    gemini: any LanguageModel,
    agents: any LanguageModel
  ) {
    self.openAI = openAI
    self.anthropic = anthropic
    self.xAI = xAI
    self.gemini = gemini
    self.agents = agents
  }

  public func complete(_ request: CompletionRequest) async throws -> String {
    try await route(request.model).complete(request)
  }

  public func prepare(for model: String) async {
    await route(model).prepare(for: model)
  }

  private func route(_ model: String) -> any LanguageModel {
    if LocalAgent(model: model) != nil { return agents }
    return switch AIProvider(model: model) {
    case .openAI: openAI
    case .anthropic: anthropic
    case .xAI: xAI
    case .gemini: gemini
    }
  }
}

/// Sends each recording to the company whose transcription model it names: Grok to xAI,
/// Gemini to Google, any other to the OpenAI server the settings name.
public struct TranscriberRouter: Transcriber {
  private let openAI: any Transcriber
  private let xAI: any Transcriber
  private let gemini: any Transcriber
  private let model: @Sendable () async -> String?

  /// - Parameter model: The transcription model in the settings now, or `nil` when they cannot
  ///   be read. `prepare` gets only that company's connection ready.
  public init(
    openAI: any Transcriber,
    xAI: any Transcriber,
    gemini: any Transcriber,
    model: @escaping @Sendable () async -> String?
  ) {
    self.openAI = openAI
    self.xAI = xAI
    self.gemini = gemini
    self.model = model
  }

  public func transcribe(_ request: TranscriptionRequest) async throws -> Transcript {
    try await route(request.model).transcribe(request)
  }

  public func prepare() async {
    guard let model = await model() else { return }
    await route(model).prepare()
  }

  private func route(_ model: String) -> any Transcriber {
    switch AIProvider(model: model) {
    case .xAI: xAI
    case .gemini: gemini
    case .openAI, .anthropic: openAI
    }
  }
}

/// Opens each live session at the company whose transcription model it names.
public struct LiveTranscriberRouter: LiveTranscriber {
  private let openAI: any LiveTranscriber
  private let xAI: any LiveTranscriber
  private let gemini: any LiveTranscriber

  public init(openAI: any LiveTranscriber, xAI: any LiveTranscriber, gemini: any LiveTranscriber) {
    self.openAI = openAI
    self.xAI = xAI
    self.gemini = gemini
  }

  public func open(_ request: LiveTranscriptionRequest) async throws -> any LiveTranscription {
    switch AIProvider(model: request.model) {
    case .xAI: try await xAI.open(request)
    case .gemini: try await gemini.open(request)
    case .openAI, .anthropic: try await openAI.open(request)
    }
  }
}

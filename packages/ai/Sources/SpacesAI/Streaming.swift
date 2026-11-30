import Foundation
import SpacesDomain

/// A `LiveTranscriber` for the streaming speech APIs of xAI and Google, which work alike: open a
/// WebSocket, say what is wanted, stream 16 kHz 16-bit sound, say the sound is over, and read
/// the text that comes back. How each company words those steps is a `StreamPlan`.
///
/// Any failure on the way makes `open` or `finish` throw. The caller then transcribes the
/// recorded file instead. The key travels in the handshake to the company's own API, as with
/// every other request.
struct StreamingTranscriber: LiveTranscriber {
  let client: Client
  /// The plan for a request, or `nil` when its model cannot transcribe live.
  let plan: @Sendable (LiveTranscriptionRequest) -> StreamPlan?

  /// How long the server gets to accept the connection and the settings. The person is
  /// speaking meanwhile, so this costs them nothing; past it, the file is used.
  static let openTime: TimeInterval = 5
  /// How long `finish` waits for the text when nobody ends the session sooner.
  static let finishTime: TimeInterval = 20
  /// The rate the sound is sent at. Both companies' models listen at 16 kHz.
  static let sampleRate = 16_000.0

  func open(_ request: LiveTranscriptionRequest) async throws -> any LiveTranscription {
    guard let plan = plan(request) else { throw Realtime.unavailable }
    let socket = try await client.socket(path: plan.path, query: plan.query)
    let session = StreamSession(socket: socket, plan: plan)
    do {
      try await session.begin()
    } catch {
      session.cancel()
      throw error
    }
    return session
  }
}

/// How one company's streaming API is spoken, for one request.
struct StreamPlan: Sendable {
  /// The endpoint under the API folder, and its query.
  var path: String
  var query: [URLQueryItem] = []
  /// Sent as soon as the socket is open.
  var opening: [String] = []
  /// Sent once the server is ready, before the first sound.
  var start: [String] = []
  /// One run of 16 kHz 16-bit little-endian sound, as the message that carries it.
  var sound: @Sendable (Data) -> URLSessionWebSocketTask.Message
  /// Sent when the sound is over.
  var end: [String]
  /// What a message from the server means. One message may say several things.
  var read: @Sendable (String) -> [StreamEvent]
  /// The words the request asked the model to prefer, to catch the list read back as text.
  var words: [String]
  var language: String?
}

/// What the server said, cut down to what the session needs.
enum StreamEvent: Sendable {
  /// The server is ready for sound.
  case ready
  /// Text that may still change.
  case interim(String)
  /// Text that is settled, to add to what was settled before.
  case settled(String)
  /// The sound is all turned into text. The text of all of it when the server gives it, else
  /// `nil`: the settled pieces are the whole of it.
  case done(String?)
  case failed
}

/// `@unchecked Sendable`: `tasks` is read and written while holding `lock`; everything else is
/// constant, or `Sendable` itself.
private final class StreamSession: LiveTranscription, @unchecked Sendable {
  let partials: AsyncStream<String>
  private let partialFeed: AsyncStream<String>.Continuation
  private let socket: URLSessionWebSocketTask
  private let plan: StreamPlan
  private let outbox: AsyncStream<Outgoing>.Continuation
  private let waiting: AsyncStream<Outgoing>
  private let state = StreamState()
  private let lock = NSLock()
  private var tasks: [Task<Void, Never>] = []

  private enum Outgoing: Sendable {
    case sound(AudioFrames)
    case end
  }

  /// How many runs of sound may wait to be sent: several minutes' worth.
  static let mostWaiting = 6_000

  init(socket: URLSessionWebSocketTask, plan: StreamPlan) {
    self.socket = socket
    self.plan = plan
    (partials, partialFeed) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
    (waiting, outbox) = AsyncStream.makeStream(
      of: Outgoing.self,
      bufferingPolicy: .bufferingOldest(StreamSession.mostWaiting)
    )
  }

  deinit {
    for task in tasks { task.cancel() }
    socket.cancel(with: .goingAway, reason: nil)
  }

  /// Opens the connection, sends the settings and returns once the server is ready for sound.
  func begin() async throws {
    socket.resume()
    let (state, socket, partialFeed, plan) = (state, socket, partialFeed, plan)
    keep(
      Task {
        while !Task.isCancelled {
          do {
            let text: String
            switch try await socket.receive() {
            case .string(let string): text = string
            case .data(let data): text = String(decoding: data, as: UTF8.self)
            @unknown default: continue
            }
            for event in plan.read(text) {
              if let heard = await state.take(event) { partialFeed.yield(heard) }
            }
          } catch {
            await state.fail()
            return
          }
        }
      }
    )
    let giveUp = Task {
      try? await Task.sleep(for: .seconds(StreamingTranscriber.openTime))
      if !Task.isCancelled { await state.fail() }
    }
    defer { giveUp.cancel() }
    do {
      for message in plan.opening { try await socket.send(.string(message)) }
    } catch {
      throw Realtime.unavailable
    }
    try await state.untilReady()
    do {
      for message in plan.start { try await socket.send(.string(message)) }
    } catch {
      throw Realtime.unavailable
    }

    let waiting = waiting
    keep(
      Task {
        var resampler = Upsampler(to: StreamingTranscriber.sampleRate)
        for await item in waiting {
          do {
            switch item {
            case .sound(let frames):
              let sound = resampler.convert(frames)
              if !sound.isEmpty { try await socket.send(plan.sound(sound)) }
            case .end:
              for message in plan.end { try await socket.send(.string(message)) }
            }
          } catch {
            await state.fail()
            return
          }
        }
      }
    )
  }

  func send(_ frames: AudioFrames) {
    guard !frames.samples.isEmpty else { return }
    if case .dropped = outbox.yield(.sound(frames)) {
      // Sound is missing from here on, so the text could not be whole.
      let state = state
      Task { await state.fail() }
    }
  }

  func finish() async throws -> Transcript {
    let state = state
    await state.end()
    outbox.yield(.end)
    outbox.finish()
    let giveUp = Task {
      try? await Task.sleep(for: .seconds(StreamingTranscriber.finishTime))
      if !Task.isCancelled { await state.fail() }
    }
    defer {
      giveUp.cancel()
      close()
    }
    var text = try await state.result().trimmingCharacters(in: .whitespacesAndNewlines)
    // The same checks the file path makes: sounds written out as words, and the hint list read back.
    if Silence.isNoise(text) || Silence.isEcho(text, of: plan.words) { text = "" }
    return Transcript(text: text, language: plan.language)
  }

  func cancel() {
    let state = state
    Task { await state.fail() }
    close()
  }

  private func keep(_ task: Task<Void, Never>) {
    lock.withLock { tasks.append(task) }
  }

  private func close() {
    outbox.finish()
    partialFeed.finish()
    let running = lock.withLock { () -> [Task<Void, Never>] in
      defer { tasks = [] }
      return tasks
    }
    for task in running { task.cancel() }
    socket.cancel(with: .normalClosure, reason: nil)
  }
}

/// Where a session stands. Everything that waits for the server waits here.
private actor StreamState {
  private var ready = false
  private var failed = false
  private var settled = ""
  private var interim = ""
  private var done: String?
  /// Whether the app has said the sound is over. A server's "done" before that ends a turn,
  /// not the session: more sound is coming.
  private var ended = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  /// Takes in one event. Returns the text heard so far when the event changed it.
  func take(_ event: StreamEvent) -> String? {
    switch event {
    case .ready:
      ready = true
    case .interim(let text):
      interim = text
      return heard
    case .settled(let text):
      settled = StreamState.join(settled, text)
      interim = ""
      return heard
    case .done(let text):
      guard ended else { return nil }
      done = text ?? settled
    case .failed:
      failed = true
    }
    wake()
    return nil
  }

  private var heard: String { StreamState.join(settled, interim) }

  /// Two runs of text, with a space between them unless one is there already.
  private static func join(_ first: String, _ second: String) -> String {
    guard let last = first.last, let next = second.first else { return first + second }
    return last.isWhitespace || next.isWhitespace ? first + second : first + " " + second
  }

  func fail() {
    failed = true
    wake()
  }

  /// Notes that the sound is over, so the server's next "done" ends the session.
  func end() { ended = true }

  func untilReady() async throws {
    while !ready, !failed { await next() }
    if failed { throw Realtime.unavailable }
  }

  /// The text of all the sound. Servers close the connection once they have sent it, so text
  /// that arrived counts even when the connection failed after it.
  func result() async throws -> String {
    while true {
      if let done { return done }
      if failed { throw Realtime.unavailable }
      await next()
    }
  }

  private func next() async {
    await withCheckedContinuation { waiters.append($0) }
  }

  private func wake() {
    let waiting = waiters
    waiters = []
    for waiter in waiting { waiter.resume() }
  }
}

/// Reads one JSON message from a server.
func jsonObject(_ text: String) -> [String: Any]? {
  try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
}

/// Writes one JSON message for a server.
func jsonText(_ object: [String: Any]) -> String {
  guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
  return String(decoding: data, as: UTF8.self)
}

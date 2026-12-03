import Foundation

// In-memory adapters for the seams. Used by the apps' demo and snapshot modes.

/// Fans one stream of values out to any number of `AsyncStream`s.
public final class Broadcaster<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuations: [UUID: AsyncStream<Value>.Continuation] = [:]

  public init() {}

  public func stream() -> AsyncStream<Value> {
    AsyncStream { continuation in
      let id = UUID()
      lock.withLock { continuations[id] = continuation }
      continuation.onTermination = { [weak self] _ in
        guard let self else { return }
        self.lock.withLock { _ = self.continuations.removeValue(forKey: id) }
      }
    }
  }

  public func send(_ value: Value) {
    let targets = lock.withLock { Array(continuations.values) }
    for target in targets { target.yield(value) }
  }
}

public actor InMemoryLibrary: Library {
  private var storedSettings: Settings
  private var storedWords: [DictionaryWord]
  private var storedSnippets: [Snippet]
  private var storedDictations: [Dictation]
  private var storedMeetings: [Meeting]
  private var storedAgents: [AgentSession]
  private var storedTasks: TaskList
  private let scratch: URL
  private let broadcaster = Broadcaster<LibraryChange>()

  public init(
    settings: Settings = Settings(),
    words: [DictionaryWord] = [],
    snippets: [Snippet] = [],
    dictations: [Dictation] = [],
    meetings: [Meeting] = [],
    agents: [AgentSession] = [],
    tasks: TaskList = TaskList()
  ) {
    storedTasks = tasks
    storedSettings = settings
    storedWords = words
    storedSnippets = snippets
    storedDictations = dictations
    storedMeetings = meetings
    storedAgents = agents
    scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("open-spaces-memory-\(UUID().uuidString)", isDirectory: true)
  }

  public func settings() -> Settings { storedSettings }

  @discardableResult
  public func updateSettings(_ change: @Sendable (inout Settings) -> Void) -> Settings {
    change(&storedSettings)
    broadcaster.send(.settings)
    return storedSettings
  }

  public func words() -> [DictionaryWord] { storedWords.sorted { $0.createdAt > $1.createdAt } }

  public func save(_ word: DictionaryWord) {
    storedWords.removeAll { $0.id == word.id }
    storedWords.append(word)
    broadcaster.send(.words)
  }

  public func deleteWord(_ id: DictionaryWord.ID) {
    storedWords.removeAll { $0.id == id }
    broadcaster.send(.words)
  }

  public func snippets() -> [Snippet] { storedSnippets.sorted { $0.createdAt > $1.createdAt } }

  public func save(_ snippet: Snippet) {
    storedSnippets.removeAll { $0.id == snippet.id }
    storedSnippets.append(snippet)
    broadcaster.send(.snippets)
  }

  public func deleteSnippet(_ id: Snippet.ID) {
    storedSnippets.removeAll { $0.id == id }
    broadcaster.send(.snippets)
  }

  public func dictations(search: String?, limit: Int?) -> [Dictation] {
    var result = storedDictations.sorted { $0.createdAt > $1.createdAt }
    if let search, !search.isEmpty {
      result = result.filter { $0.text.localizedCaseInsensitiveContains(search) }
    }
    if let limit { result = Array(result.prefix(limit)) }
    return result
  }

  public func save(_ dictation: Dictation) {
    storedDictations.removeAll { $0.id == dictation.id }
    storedDictations.append(dictation)
    if let maxAge = storedSettings.historyRetention.maxAge {
      let cutoff = Date().addingTimeInterval(-maxAge)
      storedDictations.removeAll { $0.createdAt < cutoff || maxAge == 0 }
    }
    broadcaster.send(.dictations)
  }

  public func deleteDictations(_ ids: Set<Dictation.ID>) {
    storedDictations.removeAll { ids.contains($0.id) }
    broadcaster.send(.dictations)
  }

  public func deleteAllDictations() {
    storedDictations.removeAll()
    broadcaster.send(.dictations)
  }

  public func dictationAudioDirectory() throws -> URL {
    try directory("dictations")
  }

  public func meetings(search: String?) -> [Meeting] {
    let all = storedMeetings.sorted { $0.startedAt > $1.startedAt }
    guard let search, !search.isEmpty else { return all }
    return all.filter { meeting in
      let haystack =
        [meeting.title, meeting.userNotes, meeting.notes?.summary ?? ""]
        + meeting.tags + meeting.segments.map(\.text)
        + (meeting.notes?.keyPoints ?? []) + (meeting.notes?.decisions ?? [])
        + (meeting.notes?.actionItems.map(\.text) ?? [])
      return haystack.contains { $0.localizedCaseInsensitiveContains(search) }
    }
  }

  public func meeting(_ id: Meeting.ID) -> Meeting? {
    storedMeetings.first { $0.id == id }
  }

  public func save(_ meeting: Meeting) {
    storedMeetings.removeAll { $0.id == meeting.id }
    storedMeetings.append(meeting)
    broadcaster.send(.meetings)
  }

  @discardableResult
  public func updateMeeting(_ id: Meeting.ID, _ change: @Sendable (inout Meeting) -> Void) -> Meeting? {
    guard let index = storedMeetings.firstIndex(where: { $0.id == id }) else { return nil }
    let before = storedMeetings[index]
    change(&storedMeetings[index])
    if storedMeetings[index] != before { broadcaster.send(.meetings) }
    return storedMeetings[index]
  }

  public func deleteMeeting(_ id: Meeting.ID) {
    storedMeetings.removeAll { $0.id == id }
    broadcaster.send(.meetings)
  }

  public func audioDirectory(forMeeting id: Meeting.ID) throws -> URL {
    try directory("meetings/\(id.uuidString)")
  }

  public func agentSessions() -> [AgentSession] {
    let cutoff = Date().addingTimeInterval(-AgentSession.keptFor)
    return storedAgents.filter { $0.isConnected || $0.lastActiveAt > cutoff }
      .sorted { $0.lastActiveAt > $1.lastActiveAt }
  }

  public func save(_ session: AgentSession) {
    storedAgents.removeAll { $0.id == session.id }
    storedAgents.append(session)
    broadcaster.send(.agents)
  }

  public func taskList() -> TaskList { storedTasks }

  @discardableResult
  public func updateTaskList(_ change: @Sendable (inout TaskList) throws -> Void) throws -> TaskList {
    var list = storedTasks
    try change(&list)
    if list != storedTasks {
      storedTasks = list
      broadcaster.send(.tasks)
    }
    return list
  }

  public nonisolated func changes() -> AsyncStream<LibraryChange> {
    broadcaster.stream()
  }

  private func directory(_ path: String) throws -> URL {
    let url = scratch.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}

public actor InMemorySecretStore: SecretStore {
  private var keys: [String: String] = [:]
  private var passphrase: String?

  /// - Parameters:
  ///   - apiKey: the key that is already saved, if any.
  ///   - host: the server that key was saved for. OpenAI itself unless said otherwise.
  public init(apiKey: String? = nil, host: String = APIServer.openAIHost) {
    if let apiKey, !apiKey.isEmpty { keys[host.lowercased()] = apiKey }
  }

  public func apiKey(for host: String) -> String? {
    keys[host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
  }

  public func setAPIKey(_ key: String?, host: String) {
    keys[host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] =
      (key?.isEmpty ?? true) ? nil : key
  }

  public func cloudPassphrase() -> String? {
    passphrase
  }

  public func setCloudPassphrase(_ passphrase: String?) {
    self.passphrase = (passphrase?.isEmpty ?? true) ? nil : passphrase
  }
}

/// A `CloudStore` with no bucket behind it. Connecting saves the settings and the secrets
/// as the real one does; every round succeeds and copies nothing.
public actor InMemoryCloudStore: CloudStore {
  private let library: any Library
  private let secrets: any SecretStore

  public init(library: any Library, secrets: any SecretStore) {
    self.library = library
    self.secrets = secrets
  }

  public func connect(_ cloud: CloudSettings, secretKey: String, passphrase: String?) async throws {
    let host = try cloud.endpointHost()
    guard !cloud.bucket.isEmpty, !cloud.accessKeyID.isEmpty, !secretKey.isEmpty else {
      throw SpacesError.cloud("Fill in the bucket's name and both halves of the access key.")
    }
    let passphrase = (passphrase?.isEmpty ?? true) ? nil : passphrase
    var unlocked = cloud
    unlocked.locked = passphrase != nil
    let saved = unlocked
    try await secrets.setAPIKey(secretKey, host: host)
    try await secrets.setCloudPassphrase(passphrase)
    try await library.updateSettings { $0.cloud = saved }
  }

  public func disconnect() async throws {
    if let host = try? await library.settings().cloud?.endpointHost() {
      try await secrets.setAPIKey(nil, host: host)
    }
    try await secrets.setCloudPassphrase(nil)
    try await library.updateSettings { $0.cloud = nil }
  }

  public func sync() async throws -> CloudSyncReport {
    CloudSyncReport()
  }

  public func connectServer(_ address: String, token: String) async throws {
    let url = try CloudSettings.serverAddress(address)
    guard var cloud = try await library.settings().cloud else {
      throw SpacesError.cloud("Connect your storage first.")
    }
    cloud.serverURL = url.absoluteString
    let saved = cloud
    try await secrets.setAPIKey(token, host: url.host!.lowercased())
    try await library.updateSettings { $0.cloud = saved }
  }

  public func disconnectServer() async throws {
    if let host = try? await library.settings().cloud?.server()?.host {
      try await secrets.setAPIKey(nil, host: host.lowercased())
    }
    try await library.updateSettings { $0.cloud?.serverURL = nil }
  }

  public func share(_ meeting: Meeting.ID) async throws -> URL {
    guard let server = try await library.settings().cloud?.server() else {
      throw SpacesError.cloud("Connect your own server in Settings to share meetings.")
    }
    let shared = try await library.updateMeeting(meeting) { meeting in
      meeting.share = MeetingShare(token: meeting.share?.token ?? MeetingShare.newToken(), sharedAt: Date())
    }
    guard let token = shared?.share?.token else { throw SpacesError.notFound("The meeting") }
    return server.appendingPathComponent("s").appendingPathComponent(token)
  }

  public func stopSharing(_ meeting: Meeting.ID) async throws {
    try await library.updateMeeting(meeting) { $0.share = nil }
  }
}

/// Answers every transcription with `reply`.
public struct FakeTranscriber: Transcriber {
  private let reply: @Sendable (TranscriptionRequest) async throws -> Transcript

  public init(reply: @escaping @Sendable (TranscriptionRequest) async throws -> Transcript) {
    self.reply = reply
  }

  public init(text: String) {
    self.init { _ in Transcript(text: text) }
  }

  public func transcribe(_ request: TranscriptionRequest) async throws -> Transcript {
    try await reply(request)
  }
}

/// Answers every prompt with the same text.
public struct FakeLanguageModel: LanguageModel {
  private let text: String

  public init(text: String) {
    self.text = text
  }

  public func complete(_ request: CompletionRequest) async throws -> String { text }
}

/// A capture that records nothing real. Each `emit` (or `stop`) writes a tiny
/// placeholder file per track and sends it as a chunk.
public final class FakeAudioCapture: AudioCapture, @unchecked Sendable {
  private let lock = NSLock()
  private var active: [Session] = []
  private let devices: [AudioDevice]

  public init(
    devices: [AudioDevice] = [AudioDevice(id: "built-in", name: "MacBook Pro Microphone", isDefault: true)]
  ) {
    self.devices = devices
  }

  /// The sessions started so far, oldest first.
  public var sessions: [Session] { lock.withLock { active } }

  public func microphones() async -> [AudioDevice] { devices }

  public func start(_ request: CaptureRequest) async throws -> any CaptureSession {
    let session = Session(request: request)
    lock.withLock { active.append(session) }
    return session
  }

  public final class Session: CaptureSession, @unchecked Sendable {
    public let levels: AsyncStream<Float>
    public let chunks: AsyncStream<AudioChunk>
    private let levelContinuation: AsyncStream<Float>.Continuation
    private let chunkContinuation: AsyncStream<AudioChunk>.Continuation
    private let request: CaptureRequest
    private let lock = NSLock()
    private var offset: TimeInterval = 0
    private var index = 0
    private var ended = false

    init(request: CaptureRequest) {
      self.request = request
      (levels, levelContinuation) = AsyncStream.makeStream(of: Float.self)
      (chunks, chunkContinuation) = AsyncStream.makeStream(of: AudioChunk.self)
      levelContinuation.yield(0.4)
    }

    /// No sound is handed over while it is "recorded".
    public var frames: AsyncStream<AudioFrames> { AsyncStream { $0.finish() } }

    /// Finishes a chunk of `duration` seconds on every requested track.
    public func emit(duration: TimeInterval) {
      let (start, number): (TimeInterval, Int) = lock.withLock {
        let current = (offset, index)
        offset += duration
        index += 1
        return current
      }
      for track in AudioTrack.allCases where request.tracks.contains(track) {
        let url = request.directory.appendingPathComponent("\(track.rawValue)-\(number).m4a")
        try? Data("fake audio".utf8).write(to: url)
        chunkContinuation.yield(AudioChunk(track: track, url: url, offset: start, duration: duration))
      }
    }

    public func stop() async {
      guard !end() else { return }
      emit(duration: 3)
      levelContinuation.finish()
      chunkContinuation.finish()
    }

    public func cancel() async {
      guard !end() else { return }
      levelContinuation.finish()
      chunkContinuation.finish()
    }

    /// Marks the session ended. Returns whether it already was.
    private func end() -> Bool {
      lock.withLock {
        let was = ended
        ended = true
        return was
      }
    }
  }
}

/// Takes inserted text and types it nowhere.
public struct FakeTextTarget: TextTarget {
  public init() {}

  public func context() async -> DictationContext {
    DictationContext(appName: "Notes", bundleID: "com.apple.Notes")
  }

  public func selectedText() async -> String? { nil }

  public func insert(_ text: String) async throws {}
}

@MainActor
public final class FakePermissions: Permissions {
  private var statuses: [Permission: PermissionStatus]
  public let needed: [Permission]

  public init(
    needed: [Permission] = [.microphone, .accessibility, .systemAudio],
    statuses: [Permission: PermissionStatus] = [:]
  ) {
    self.needed = needed
    self.statuses = statuses
  }

  public func status(_ permission: Permission) -> PermissionStatus {
    statuses[permission] ?? .notDetermined
  }

  @discardableResult
  public func request(_ permission: Permission) async -> PermissionStatus {
    statuses[permission] = .granted
    return .granted
  }
}

/// A calendar that holds only the events it was given.
public struct FakeMeetingCalendar: MeetingCalendar {
  private let events: [CalendarEvent]

  public init(events: [CalendarEvent] = []) {
    self.events = events
  }

  public func calls(at date: Date) async -> [CalendarEvent] {
    events.filter { $0.start <= date && date < $0.end }.sorted { $0.start > $1.start }
  }
}

/// Made-up content for demos and snapshots. Nothing here is real user data.
public enum SampleData {
  public static func library(now: Date = Date(), onboarded: Bool = true) -> InMemoryLibrary {
    let meetings = meetings(now: now)
    return InMemoryLibrary(
      settings: Settings(
        userName: "Alex",
        onboardedAt: onboarded ? now.addingTimeInterval(-20 * 86_400) : nil
      ),
      words: words(now: now),
      snippets: snippets(now: now),
      dictations: dictations(now: now),
      meetings: meetings,
      agents: agents(now: now),
      tasks: linkedTasks(now: now, meetings: meetings)
    )
  }

  /// The sample tasks, one of them tied to a sample meeting and carrying notes.
  private static func linkedTasks(now: Date, meetings: [Meeting]) -> TaskList {
    var list = tasks(now: now)
    let sync = meetings.first { $0.title == "Weekly product sync" }
    if let index = list.tasks.firstIndex(where: { $0.text.hasPrefix("Follow up with Sam") }) {
      list.tasks[index].meeting = sync?.id
      list.tasks[index].notes =
        "Sam said the migration should finish on Thursday. Ask about the rollback plan."
    }
    return list
  }

  /// A few tasks for yesterday, today and tomorrow, two that repeat, and two an AI tool suggested.
  public static func tasks(now: Date = Date()) -> TaskList {
    let today = TaskDay.today(now)
    let entries: [(String, Int, String, TaskStatus, String?, TaskRepeat?)] = [
      ("Reply to Priya about the launch date", -1, "General", .open, nil, nil),
      ("Book the flight for the offsite", -1, "General", .done, nil, nil),
      ("Check the support inbox", 0, "Gooseworks", .open, nil, .weekdays),
      ("Review the Gooseworks onboarding flow", 0, "Gooseworks", .open, nil, nil),
      ("Send the weekly update", 0, "General", .open, nil, .weekly),
      ("Write the release notes for 0.3", 0, "Gooseworks", .done, nil, nil),
      ("Follow up with Sam on the billing migration", 0, "Gooseworks", .staged, "claude-code", nil),
      ("Plan next week's interviews", 1, "General", .open, nil, nil),
      ("Draft the pricing page copy", 1, "Gooseworks", .staged, "codex-mcp-client", nil),
    ]
    return TaskList(
      tasks: entries.enumerated().map { index, entry in
        DailyTask(
          text: entry.0,
          day: today.adding(days: entry.1),
          category: entry.2,
          status: entry.3,
          addedBy: entry.4 == nil ? .me : .agent,
          agent: entry.4,
          createdAt: now.addingTimeInterval(Double(index - entries.count) * 600),
          repeats: entry.5
        )
      }
    )
  }

  /// Claude Code, connected and used a few minutes ago.
  public static func agents(now: Date = Date()) -> [AgentSession] {
    [
      AgentSession(
        pid: 4_242,
        client: AgentClient(name: "claude-code", version: "2.1.0"),
        startedAt: now.addingTimeInterval(-2 * 3_600),
        lastActiveAt: now.addingTimeInterval(-180),
        lastTool: "meetings_search"
      )
    ]
  }

  public static func words(now: Date = Date()) -> [DictionaryWord] {
    [
      DictionaryWord(
        text: "Kubernetes",
        replaces: "cooper netties",
        createdAt: now.addingTimeInterval(-3_600)
      ),
      DictionaryWord(text: "Spaces", createdAt: now.addingTimeInterval(-7_200)),
      DictionaryWord(text: "Priya Raman", createdAt: now.addingTimeInterval(-86_400)),
      DictionaryWord(
        text: "PostgreSQL",
        replaces: "post gres",
        createdAt: now.addingTimeInterval(-2 * 86_400)
      ),
    ]
  }

  public static func snippets(now: Date = Date()) -> [Snippet] {
    [
      Snippet(
        trigger: "my calendar link",
        expansion: "https://cal.example.com/alex",
        createdAt: now.addingTimeInterval(-3_600)
      ),
      Snippet(
        trigger: "intro email",
        expansion: "Hi! Great to meet you. I'd love to find 30 minutes to chat this week.",
        createdAt: now.addingTimeInterval(-86_400)
      ),
    ]
  }

  public static func dictations(now: Date = Date()) -> [Dictation] {
    let entries: [(TimeInterval, String, String, TimeInterval)] = [
      (-600, "Slack", "Sounds good, I'll take a look at the pull request after lunch and leave comments.", 6),
      (-4_200, "Mail", "Hi Priya, thanks for the update. Could we move the review to Thursday at 3 pm?", 7),
      (
        -9_000, "Notes",
        "Ideas for the launch post: start with the problem, show the demo, end with the roadmap.", 8
      ),
      (-86_400 - 1_800, "Linear", "Fix the flaky upload test and add a retry around the storage call.", 5),
      (-86_400 - 7_200, "Messages", "running ten minutes late, order me a flat white please", 4),
      (
        -2 * 86_400 - 3_000, "Cursor",
        "Rename the handler to processUpload and add a doc comment that explains the retry.", 7
      ),
    ]
    return entries.map { offset, app, text, duration in
      Dictation(
        createdAt: now.addingTimeInterval(offset),
        rawText: text,
        text: text,
        duration: duration,
        appName: app
      )
    }
  }

  /// One call going on now, for a demo calendar.
  public static func calendar(now: Date = Date()) -> [CalendarEvent] {
    [
      CalendarEvent(
        id: "demo-design-review",
        title: "Design review",
        start: now.addingTimeInterval(-120),
        end: now.addingTimeInterval(1_680),
        attendees: ["Priya Raman", "Jordan Lee"]
      )
    ]
  }

  public static func meetings(now: Date = Date()) -> [Meeting] {
    let start = now.addingTimeInterval(-26 * 3_600)
    let standup = Meeting(
      title: "Weekly product sync",
      startedAt: start,
      endedAt: start.addingTimeInterval(1_860),
      status: .ready,
      segments: [
        TranscriptSegment(
          speaker: .me,
          start: 2,
          end: 9,
          text: "Thanks for joining. Let's start with the launch date."
        ),
        TranscriptSegment(
          speaker: .named("Priya"),
          start: 10,
          end: 21,
          text: "We're on track for the 14th. The only open risk is the billing migration."
        ),
        TranscriptSegment(
          speaker: .me,
          start: 22,
          end: 30,
          text: "Okay. I'll check in with Sam about billing today. Thanks, Priya. Jordan, how is the copy?"
        ),
        TranscriptSegment(
          speaker: .named("Jordan"),
          start: 31,
          end: 44,
          text: "I can have the onboarding copy ready by Wednesday so design can review it."
        ),
        TranscriptSegment(
          speaker: .unnamed(3),
          start: 45,
          end: 50,
          text: "Support is ready for the launch as well."
        ),
      ],
      notes: MeetingNotes(
        summary:
          "The team confirmed the launch is on track for the 14th. Billing migration is the one open risk. "
          + "Onboarding copy will be ready for design review mid-week.",
        keyPoints: [
          "Launch stays on the 14th", "Billing migration is the main risk", "Onboarding copy due Wednesday",
        ],
        decisions: ["Keep the launch date"],
        actionItems: [
          ActionItem(text: "Check in with Sam about the billing migration", owner: "Alex"),
          ActionItem(text: "Send onboarding copy to design", owner: "Jordan", done: true),
        ]
      ),
      userNotes: "Follow up on pricing page next week.",
      tags: ["product"]
    )
    let interviewStart = now.addingTimeInterval(-3 * 86_400)
    let interview = Meeting(
      title: "Customer call with Northwind",
      startedAt: interviewStart,
      endedAt: interviewStart.addingTimeInterval(2_700),
      status: .ready,
      segments: [
        TranscriptSegment(
          speaker: .others,
          start: 4,
          end: 15,
          text: "Our team mostly dictates notes after site visits."
        ),
        TranscriptSegment(speaker: .me, start: 16, end: 22, text: "How do those notes get shared today?"),
      ],
      notes: MeetingNotes(
        summary: "Northwind's field team dictates notes after site visits and shares them by email.",
        keyPoints: ["Notes are dictated on phones", "Sharing happens over email"],
        actionItems: [ActionItem(text: "Send a summary and pricing", owner: "Alex")]
      ),
      tags: ["customer"],
      attendees: ["Dana Whitfield", "Luis Ortega"]
    )
    let untitledStart = now.addingTimeInterval(-6 * 86_400)
    let short = Meeting(
      title: "1:1 with Jordan",
      startedAt: untitledStart,
      endedAt: untitledStart.addingTimeInterval(1_500),
      status: .ready,
      segments: [TranscriptSegment(speaker: .me, start: 1, end: 6, text: "How is the week going?")]
    )
    return [standup, interview, short]
  }
}

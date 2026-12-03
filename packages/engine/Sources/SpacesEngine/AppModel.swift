import Foundation
import Observation
import SpacesDomain

/// What the host app offers to shared screens.
public struct HostActions: Sendable {
  /// Path of the bundled `spaces` agent tool, when there is one.
  public var agentToolPath: String?
  /// Folder that holds the library, when it can be shown to the user.
  public var dataFolder: URL?
  /// Turns "open at login" on or off.
  public var setLaunchAtLogin: @MainActor @Sendable (Bool) -> Void
  /// Shows a file or folder in the system file browser.
  public var reveal: @MainActor @Sendable (URL) -> Void
  /// Global shortcuts changed: the host must re-register them.
  public var shortcutsChanged: @MainActor @Sendable () -> Void
  /// Looks for a new version of the app now and shows what it finds.
  /// `nil` where the app is not updated this way (a demo).
  public var checkForUpdates: (@MainActor @Sendable () -> Void)?

  public init(
    agentToolPath: String? = nil,
    dataFolder: URL? = nil,
    setLaunchAtLogin: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
    reveal: @escaping @MainActor @Sendable (URL) -> Void = { _ in },
    shortcutsChanged: @escaping @MainActor @Sendable () -> Void = {},
    checkForUpdates: (@MainActor @Sendable () -> Void)? = nil
  ) {
    self.agentToolPath = agentToolPath
    self.dataFolder = dataFolder
    self.setLaunchAtLogin = setLaunchAtLogin
    self.reveal = reveal
    self.shortcutsChanged = shortcutsChanged
    self.checkForUpdates = checkForUpdates
  }
}

/// The one object screens talk to.
///
/// Holds a live copy of the library (kept fresh from `Library.changes()`, so
/// edits made by an agent show up too), the two engines and the platform
/// services. Screens read the cached values and write through `run`.
@MainActor
@Observable
public final class AppModel {
  public struct Dependencies {
    public var library: any Library
    public var secrets: any SecretStore
    /// The user's own cloud storage, which keeps a copy of the library for their other Macs.
    public var cloud: any CloudStore
    public var capture: any AudioCapture
    public var transcriber: any Transcriber
    /// Writes dictated words while the person is still speaking, when the chosen model can.
    /// `nil` to always transcribe the finished recording.
    public var liveTranscriber: (any LiveTranscriber)?
    public var languageModel: any LanguageModel
    public var target: any TextTarget
    public var permissions: any Permissions
    /// The calls on the calendar, for meetings recorded during one. `nil` where there is no calendar.
    public var calendar: (any MeetingCalendar)?
    public var host: HostActions
    /// Asks the server the settings name whether a key works. Throws `SpacesError` when it does not.
    public var checkAPIKey: @Sendable (String) async throws -> Void
    /// Asks another company (Anthropic, xAI, Google) whether a key for its models works. Throws
    /// `SpacesError` when it does not.
    public var checkProviderKey: @Sendable (AIProvider, String) async throws -> Void

    public init(
      library: any Library,
      secrets: any SecretStore,
      cloud: any CloudStore,
      capture: any AudioCapture,
      transcriber: any Transcriber,
      liveTranscriber: (any LiveTranscriber)? = nil,
      languageModel: any LanguageModel,
      target: any TextTarget,
      permissions: any Permissions,
      calendar: (any MeetingCalendar)? = nil,
      host: HostActions = HostActions(),
      checkAPIKey: @escaping @Sendable (String) async throws -> Void,
      checkProviderKey: @escaping @Sendable (AIProvider, String) async throws -> Void
    ) {
      self.library = library
      self.secrets = secrets
      self.cloud = cloud
      self.capture = capture
      self.transcriber = transcriber
      self.liveTranscriber = liveTranscriber
      self.languageModel = languageModel
      self.target = target
      self.permissions = permissions
      self.calendar = calendar
      self.host = host
      self.checkAPIKey = checkAPIKey
      self.checkProviderKey = checkProviderKey
    }
  }

  // Services
  public let library: any Library
  public let secrets: any SecretStore
  public let cloud: any CloudStore
  public let capture: any AudioCapture
  public let permissions: any Permissions
  /// The calls on the calendar. `nil` where there is no calendar.
  public let calendar: (any MeetingCalendar)?
  public let host: HostActions
  public let dictation: DictationEngine
  public let meetings: MeetingEngine
  private let checkAPIKey: @Sendable (String) async throws -> Void
  private let checkProviderKey: @Sendable (AIProvider, String) async throws -> Void

  // Live copy of the library
  public private(set) var settings = Settings()
  public private(set) var words: [DictionaryWord] = []
  public private(set) var snippets: [Snippet] = []
  public private(set) var dictations: [Dictation] = []
  public private(set) var meetingList: [Meeting] = []
  /// Daily tasks and their categories.
  public private(set) var taskList = TaskList()
  /// The AI tools using Spaces through `spaces mcp`, most recently used first. See
  /// `Library.agentSessions()`.
  public private(set) var agentSessions: [AgentSession] = []
  /// Whether a key is saved for the server the settings name right now. A key saved for
  /// another server does not count: it is never sent to this one.
  public private(set) var hasAPIKey = false
  /// The companies other than OpenAI (Anthropic, xAI, Google) with a key saved, so their
  /// models can be used.
  public private(set) var providerKeys: Set<AIProvider> = []
  /// False until the first `load()` has finished.
  public private(set) var isLoaded = false
  /// The most recent error from `run`, for screens to show. Set to `nil` to dismiss.
  public var errorMessage: String?
  /// How the copy in the user's cloud storage is doing. `.off` while none is connected.
  /// A round that fails in the background shows here, not in `errorMessage`.
  public var cloudSync: CloudSyncState { cloudSchedule.state }

  private let cloudSchedule: CloudSchedule

  @ObservationIgnored private var observer: Task<Void, Never>?
  /// Looks again in a while while an agent is connected: a server that is stopped without
  /// warning leaves no change behind to notice.
  @ObservationIgnored private var agentCheck: Task<Void, Never>?
  /// The newest settings change made here that is on its way to the library. Changes are
  /// stored one after another, in the order they were made.
  @ObservationIgnored private var settingsWrite: Task<Void, Never>?
  /// How many settings changes made here are not stored yet. While there are any, what the
  /// library holds is older than what is on screen and must not be shown.
  @ObservationIgnored private var settingsWrites = 0
  /// Goes up with every settings change made here, so a read that began before a change
  /// knows it is out of date.
  @ObservationIgnored private var settingsEpoch = 0
  /// What the host was last told about "open at login" by a change made here, until that
  /// change is known to be stored.
  @ObservationIgnored private var launchAtLoginTold: Bool?
  /// The finished meetings when the library last said meetings changed, to tell a change that
  /// is copied from one that is not.
  @ObservationIgnored private var finishedMeetings: [Meeting] = []

  public init(_ dependencies: Dependencies) {
    library = dependencies.library
    secrets = dependencies.secrets
    cloud = dependencies.cloud
    cloudSchedule = CloudSchedule(cloud: dependencies.cloud)
    capture = dependencies.capture
    permissions = dependencies.permissions
    calendar = dependencies.calendar
    host = dependencies.host
    checkAPIKey = dependencies.checkAPIKey
    checkProviderKey = dependencies.checkProviderKey
    let checked = AddressChecked(
      library: dependencies.library,
      transcriber: dependencies.transcriber,
      languageModel: dependencies.languageModel
    )
    dictation = DictationEngine(
      library: dependencies.library,
      capture: dependencies.capture,
      transcriber: checked,
      // The engine itself opens no live session while the address cannot be used.
      liveTranscriber: dependencies.liveTranscriber,
      languageModel: checked,
      target: dependencies.target
    )
    meetings = MeetingEngine(
      library: dependencies.library,
      capture: dependencies.capture,
      transcriber: checked,
      languageModel: checked,
      calendar: dependencies.calendar
    )
  }

  public var stats: DictationStats { DictationStats(dictations) }

  /// Reads everything once and then keeps the copy fresh. Safe to call again.
  ///
  /// The first call also tidies up after a quit in the middle of a dictation
  /// (`DictationEngine.recoverUnfinished`).
  public func load() async {
    let firstLoad = observer == nil
    if observer == nil {
      let stream = library.changes()
      observer = Task { [weak self] in
        for await change in stream {
          await self?.refresh([change])
          self?.noteCloudChange(change)
        }
      }
    }
    await refresh(Set(LibraryChange.allCases))
    await refreshKeyState()
    isLoaded = true
    finishedMeetings = finishedMeetingList
    followCloudSetting()
    if firstLoad { await dictation.recoverUnfinished() }
  }

  /// Runs a write. Errors land in `errorMessage` instead of being thrown.
  public func run(_ work: @escaping @MainActor @Sendable (AppModel) async throws -> Void) {
    Task { await attempt(work) }
  }

  /// Like `run`, but waits for the write. Returns whether it succeeded.
  @discardableResult
  public func attempt(_ work: @MainActor @Sendable (AppModel) async throws -> Void) async -> Bool {
    do {
      try await work(self)
      return true
    } catch {
      errorMessage = message(for: error)
      return false
    }
  }

  /// Changes settings: the copy updates at once, the library right after.
  ///
  /// What screens see never jumps back to an older value while changes are on their way to
  /// the library, and when a change cannot be stored the copy goes back to what is stored
  /// (and `errorMessage` says why).
  public func update(_ change: @escaping @Sendable (inout Settings) -> Void) {
    let before = settings
    change(&settings)
    let after = settings
    if before.launchAtLogin != after.launchAtLogin {
      host.setLaunchAtLogin(after.launchAtLogin)
      launchAtLoginTold = after.launchAtLogin
    }
    if before.apiBaseURL != after.apiBaseURL { Task { await refreshKeyState() } }
    settingsEpoch += 1
    settingsWrites += 1
    let earlier = settingsWrite
    let write = Task {
      // One after another, in the order the changes were made.
      await earlier?.value
      await attempt { model in
        try await model.library.updateSettings(change)
        if before.shortcuts != after.shortcuts { model.host.shortcutsChanged() }
      }
    }
    settingsWrite = write
    // What follows the write is kept out of the chain, so the next change never waits for a read.
    Task {
      await write.value
      settingsWrites -= 1
      guard settingsWrites == 0 else { return }
      // Everything changed here has been tried. Show what is really stored: after a failure
      // that takes back the value that was not saved, and otherwise it picks up what somebody
      // else changed in the meantime.
      await refresh([.settings])
      guard settingsWrites == 0, let told = launchAtLoginTold else { return }
      launchAtLoginTold = nil
      if told != settings.launchAtLogin { host.setLaunchAtLogin(settings.launchAtLogin) }
    }
  }

  /// Checks a key with the server the settings name and stores it, for that server, when it
  /// works. Throws `SpacesError` when it does not: `.invalidServerAddress` when the custom
  /// server address cannot be used (nothing is sent anywhere then).
  public func saveAPIKey(_ key: String) async throws {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw SpacesError.missingAPIKey }
    // The stored settings decide where the key is checked, so they decide whose key it is.
    await settingsWrite?.value
    let server = try await library.settings().apiServer()
    try await checkAPIKey(trimmed)
    try await secrets.setAPIKey(trimmed, host: server.host)
    // The copy of the settings may be a moment behind the library (a screen can store the
    // address and save the key in one go), so catch up before saying whether there is a key.
    await refresh([.settings])
    await refreshKeyState()
  }

  /// Removes the key saved for the server the settings name. Throws `SpacesError` when the
  /// key could not be removed.
  public func removeAPIKey() async throws {
    await settingsWrite?.value
    let server = try await library.settings().apiServer()
    try await secrets.setAPIKey(nil, host: server.host)
    await refreshKeyState()
  }

  /// The company whose key turning speech into text needs, when that key is not saved: `nil`
  /// when dictation can start. OpenAI itself needs a key. A server of the person's own may
  /// not, and an address that cannot be used is not a missing key either.
  public var missingSpeechKey: AIProvider? {
    let provider = settings.transcriptionProvider
    guard provider == .openAI else { return providerKeys.contains(provider) ? nil : provider }
    guard !hasAPIKey, let server = try? settings.apiServer(), server.isOpenAI else { return nil }
    return .openAI
  }

  /// Whether a key is saved for `provider`. For `.openAI` this is `hasAPIKey`: the key of the
  /// server the settings name.
  public func hasKey(for provider: AIProvider) -> Bool {
    provider == .openAI ? hasAPIKey : providerKeys.contains(provider)
  }

  /// Checks a key with another company (Anthropic, xAI, Google) and stores it, for that
  /// company's API, when it works. Its models use it. Throws `SpacesError` when it does not work.
  /// For OpenAI and the custom server, use `saveAPIKey`.
  public func saveKey(_ key: String, for provider: AIProvider) async throws {
    guard let server = provider.server else { return try await saveAPIKey(key) }
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw SpacesError.provider(provider, .missingAPIKey) }
    try await checkProviderKey(provider, trimmed)
    try await secrets.setAPIKey(trimmed, host: server.host)
    await refreshKeyState()
  }

  /// Removes the key of another company. Throws `SpacesError` when it could not be removed.
  public func removeKey(for provider: AIProvider) async throws {
    guard let server = provider.server else { return try await removeAPIKey() }
    try await secrets.setAPIKey(nil, host: server.host)
    await refreshKeyState()
  }

  /// Connects the user's cloud storage (see `CloudStore.connect`), then copies the library
  /// there at once and from then on. Throws `SpacesError.cloud` with a plain message when the
  /// storage cannot be used; nothing is saved then.
  public func connectCloud(_ cloud: CloudSettings, secretKey: String, passphrase: String?) async throws {
    let wasOn = cloudSchedule.isOn
    try await self.cloud.connect(cloud, secretKey: secretKey, passphrase: passphrase)
    await refresh([.settings])
    // The first round runs when copying starts; copying that was on already runs one more.
    if wasOn { cloudSchedule.syncNow() } else { cloudSchedule.start() }
  }

  /// Stops copying to the user's cloud storage. The bucket and this Mac's library stay as they
  /// are. Throws `SpacesError` when the connection could not be forgotten.
  public func disconnectCloud() async throws {
    try await cloud.disconnect()
    cloudSchedule.stop()
    await refresh([.settings])
  }

  /// Copies to and from the user's cloud storage now, or right after the round under way.
  /// Does nothing while none is connected.
  public func syncCloudNow() {
    cloudSchedule.syncNow()
  }

  /// The user's own Spaces server (see `CloudSettings.serverURL`), or `nil` when none is
  /// connected or its address cannot be used.
  public var cloudServer: URL? {
    (try? settings.cloud?.server()) ?? nil
  }

  /// Connects the user's own Spaces server at `address`, which must answer to `token` and read
  /// the connected bucket. Throws `SpacesError.cloud` with a plain message when it does not;
  /// nothing is saved then.
  public func connectServer(_ address: String, token: String) async throws {
    try await cloud.connectServer(address, token: token)
    await refresh([.settings])
  }

  /// Forgets the user's own server and its password. Shared pages keep working until they are
  /// stopped. Throws `SpacesError` when it could not be forgotten.
  public func disconnectServer() async throws {
    try await cloud.disconnectServer()
    await refresh([.settings])
  }

  /// The password of the user's own server, to build the address AI tools use. `nil` when no
  /// server is connected or its password is not saved on this Mac. Show it only when asked.
  public func serverToken() async -> String? {
    guard let host = cloudServer?.host?.lowercased() else { return nil }
    return (try? await secrets.apiKey(for: host)) ?? nil
  }

  /// Publishes the notes of a finished meeting on the user's own server, or writes its page
  /// again, and returns the link. Throws `SpacesError.cloud` when no server is connected or the
  /// storage cannot be reached.
  @discardableResult
  public func shareMeeting(_ id: Meeting.ID) async throws -> URL {
    let link = try await cloud.share(id)
    await refresh([.meetings])
    return link
  }

  /// Takes a meeting's page down, so its link stops working.
  public func stopSharingMeeting(_ id: Meeting.ID) async throws {
    try await cloud.stopSharing(id)
    await refresh([.meetings])
  }

  /// Deletes a meeting from the library. A shared meeting's page is taken down first, so its
  /// link stops working at once. When the page cannot be taken down (no connection, no server),
  /// the meeting is deleted all the same, `errorMessage` says so, and the next sync removes the
  /// page. Throws `SpacesError` when the meeting itself could not be deleted.
  public func deleteMeeting(_ id: Meeting.ID) async throws {
    var pageLeft = false
    if (try? await library.meeting(id))?.share != nil {
      do {
        try await cloud.stopSharing(id)
      } catch {
        pageLeft = true
      }
    }
    try await library.deleteMeeting(id)
    if pageLeft {
      // Only a sync with that bucket can take the page down later.
      errorMessage = settings.cloud == nil ? Self.sharedPageLeftDisconnected : Self.sharedPageLeft
    }
  }

  static let sharedPageLeft =
    "The meeting is deleted, but its shared page could not be taken down yet. Spaces will remove "
    + "it the next time it syncs."
  static let sharedPageLeftDisconnected =
    "The meeting is deleted, but its shared page is still up, because no storage is connected. "
    + "Connect the same storage in Settings → Cloud and Spaces will remove it."

  /// The link of a shared meeting's page, or `nil` when it is not shared or no server is connected.
  public func shareLink(for meeting: Meeting) -> URL? {
    guard let token = meeting.share?.token, let server = cloudServer else { return nil }
    return server.appendingPathComponent("s").appendingPathComponent(token)
  }

  /// Marks onboarding as finished.
  public func finishOnboarding(userName: String) {
    update { settings in
      settings.userName = userName.trimmingCharacters(in: .whitespacesAndNewlines)
      settings.onboardedAt = Date()
    }
  }

  /// Copies while the settings name cloud storage, and only then. Waits for the first `load()`.
  private func followCloudSetting() {
    guard isLoaded else { return }
    if settings.cloud == nil { cloudSchedule.stop() } else { cloudSchedule.start() }
  }

  private var finishedMeetingList: [Meeting] {
    meetingList.filter { $0.status != .recording && $0.status != .processing }
  }

  /// Asks for a round soon after something that is copied changed. A meeting counts once it is
  /// finished: one being recorded or processed changes often and is not copied yet.
  private func noteCloudChange(_ change: LibraryChange) {
    switch change {
    case .words, .snippets, .tasks:
      cloudSchedule.changed()
    case .meetings:
      let finished = finishedMeetingList
      guard finished != finishedMeetings else { return }
      finishedMeetings = finished
      cloudSchedule.changed()
    case .settings, .dictations, .agents:
      break
    }
  }

  private func refresh(_ changes: Set<LibraryChange>) async {
    do {
      if changes.contains(.settings) { try await refreshSettings() }
      if changes.contains(.words) { words = try await library.words() }
      if changes.contains(.snippets) { snippets = try await library.snippets() }
      if changes.contains(.dictations) {
        let history = try await library.dictations()
        // The dictation being turned into text right now has a "not finished" entry on disk,
        // in case the app quits. It is not a failure to show unless that happens.
        dictations = history.filter { $0.id != dictation.unfinished }
      }
      if changes.contains(.meetings) { meetingList = try await library.meetings() }
      if changes.contains(.tasks) { taskList = try await library.taskList() }
      if changes.contains(.agents) {
        let sessions = try await library.agentSessions()
        if sessions != agentSessions { agentSessions = sessions }
        checkAgentsLater()
      }
    } catch {
      errorMessage = message(for: error)
    }
  }

  private func checkAgentsLater() {
    agentCheck?.cancel()
    guard agentSessions.contains(where: \.isConnected) else { return }
    agentCheck = Task { [weak self] in
      try? await Task.sleep(for: .seconds(30))
      guard !Task.isCancelled else { return }
      await self?.refresh([.agents])
    }
  }

  /// Takes the stored settings as the copy, unless a change made here is newer than them.
  private func refreshSettings() async throws {
    guard settingsWrites == 0 else { return }
    let epoch = settingsEpoch
    let stored = try await library.settings()
    // A change made here while the read was under way is newer than what was read.
    guard epoch == settingsEpoch, settingsWrites == 0 else { return }
    let server = settings.apiBaseURL
    if settings != stored { settings = stored }
    followCloudSetting()
    // Also reached when an agent or a hand edit changes the address in the settings file.
    if stored.apiBaseURL != server { await refreshKeyState() }
  }

  /// Works out `hasAPIKey` for the server the settings name now, and `providerKeys`.
  private func refreshKeyState() async {
    var others: Set<AIProvider> = []
    for provider in AIProvider.allCases {
      guard let server = provider.server else { continue }
      if ((try? await secrets.apiKey(for: server.host)) ?? nil) != nil { others.insert(provider) }
    }
    if others != providerKeys { providerKeys = others }
    let address = settings.apiBaseURL
    var saved = false
    if let server = try? APIServer(address: address) {
      saved = ((try? await secrets.apiKey(for: server.host)) ?? nil) != nil
    }
    // The address changed again while the key was being read: that change asks again.
    guard address == settings.apiBaseURL else { return }
    hasAPIKey = saved
  }

  /// The message for an error, naming the server the person set when it is not OpenAI.
  private func message(for error: any Error) -> String {
    guard let known = error as? SpacesError, let server = try? settings.apiServer() else {
      return error.localizedDescription
    }
    return known.message(server: server)
  }
}

/// Sends nothing while the custom server address in the settings cannot be used.
///
/// The OpenAI adapter refuses such an address too, when it is handed the address as text.
/// This holds whatever the app wired in, for dictation and for meetings: a mistyped address
/// is an error (`SpacesError.invalidServerAddress`), and never a reason to send audio to
/// OpenAI instead. Settings that cannot be read send nothing either. A request for a Claude,
/// Grok or Gemini model goes to that company, not to that server, so the address does not hold
/// it up, and neither does one for a tool on this Mac (`LocalAgent`).
struct AddressChecked: Transcriber, LanguageModel {
  let library: any Library
  let transcriber: any Transcriber
  let languageModel: any LanguageModel

  func transcribe(_ request: TranscriptionRequest) async throws -> Transcript {
    let settings = try await library.settings()
    // A Claude name here goes to the OpenAI server: Anthropic turns no speech into text.
    let provider = AIProvider(model: request.model)
    if !provider.transcribes || provider.server == nil { _ = try settings.apiServer() }
    return try await transcriber.transcribe(request)
  }

  func complete(_ request: CompletionRequest) async throws -> String {
    let settings = try await library.settings()
    if AddressChecked.usesServer(request.model) { _ = try settings.apiServer() }
    return try await languageModel.complete(request)
  }

  func prepare() async {
    guard let settings = try? await library.settings() else { return }
    if settings.transcriptionProvider == .openAI, (try? settings.apiServer()) == nil { return }
    await transcriber.prepare()
  }

  func prepare(for model: String) async {
    guard let settings = try? await library.settings() else { return }
    if AddressChecked.usesServer(model), (try? settings.apiServer()) == nil { return }
    await languageModel.prepare(for: model)
  }

  /// Whether a text model is asked at the server the settings name.
  private static func usesServer(_ model: String) -> Bool {
    LocalAgent(model: model) == nil && AIProvider(model: model).server == nil
  }
}

extension AppModel {
  /// An app model backed entirely by in-memory fakes and made-up data, for
  /// demos and snapshots. Call `load()` before showing it.
  public static func demo(
    onboarded: Bool = true,
    hasAPIKey: Bool = true,
    permissions: [Permission: PermissionStatus] = [
      .microphone: .granted, .accessibility: .granted, .systemAudio: .granted,
    ]
  ) -> AppModel {
    let library = SampleData.library(onboarded: onboarded)
    let secrets = InMemorySecretStore(apiKey: hasAPIKey ? "sk-demo" : nil)
    return AppModel(
      Dependencies(
        library: library,
        secrets: secrets,
        cloud: InMemoryCloudStore(library: library, secrets: secrets),
        capture: FakeAudioCapture(),
        transcriber: FakeTranscriber(text: "This is a demo dictation."),
        languageModel: FakeLanguageModel(text: "This is a demo dictation."),
        target: FakeTextTarget(),
        permissions: FakePermissions(statuses: permissions),
        calendar: FakeMeetingCalendar(events: SampleData.calendar()),
        host: HostActions(agentToolPath: "/Applications/Spaces.app/Contents/MacOS/spaces"),
        checkAPIKey: { key in
          if !key.hasPrefix("sk-") { throw SpacesError.invalidAPIKey }
        },
        checkProviderKey: { provider, key in
          if key.count < 8 { throw SpacesError.provider(provider, .invalidAPIKey) }
        }
      )
    )
  }
}

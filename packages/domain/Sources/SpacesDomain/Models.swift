import Foundation

// MARK: - Settings

/// Everything the user can configure. Stored as one JSON document.
/// A key that is missing from the file gets its default.
public struct Settings: Codable, Sendable, Equatable {
  /// The name asked for during onboarding. Used in greetings and passed to the
  /// language model so it can spell the user's name.
  public var userName: String
  /// Set once the onboarding flow has been completed.
  public var onboardedAt: Date?

  /// Transcription model, e.g. `gpt-live-transcribe`. A Grok model (`grok-…`) is asked at xAI and a
  /// Gemini model (`gemini-…`) at Google, each with its own key; any other at the OpenAI server.
  public var transcriptionModel: String
  /// Model used for clean-up, command mode and meeting notes. A Claude, Grok or Gemini model is
  /// asked at Anthropic, xAI or Google with that company's key; any other at the OpenAI server.
  /// See `AIProvider`. A tool on this Mac (`codex`, `claude-code`, see `LocalAgent`) is
  /// run instead, on the person's own plan, with no key.
  public var textModel: String
  /// Model used for meeting notes and questions about a meeting, named the same way as
  /// `textModel`, or `nil` to use `textModel`. Lets dictation stay on a fast API model while
  /// meetings use a slower one, such as a tool on this Mac. See `meetingTextModel`.
  public var notesModel: String?
  /// ISO 639-1 code of the spoken language, or `nil` to auto-detect.
  public var language: String?
  /// Base URL of an OpenAI-compatible server, or `nil` for `https://api.openai.com/v1`.
  /// Lets people point the app at a proxy or a local model server.
  public var apiBaseURL: String?

  /// When on, the raw transcript is polished by the language model
  /// (filler words removed, punctuation fixed, style applied).
  public var smartFormatting: Bool
  /// Writing style per kind of app.
  public var styles: [AppCategory: WritingStyle]

  /// Global keyboard shortcuts (macOS).
  public var shortcuts: [ShortcutAction: KeyCombo]
  /// Unique ID of the chosen input device, or `nil` for the system default.
  public var microphoneID: String?
  public var playSounds: Bool
  /// Mute the Mac's sound output (music, videos) while a dictation is being recorded.
  public var muteWhileDictating: Bool
  public var showPill: Bool
  public var launchAtLogin: Bool
  /// Keep audio of dictations so a failed one can be retried.
  public var keepDictationAudio: Bool
  /// How long dictation history is kept.
  public var historyRetention: HistoryRetention

  public var meetings: MeetingSettings
  /// When on, every task an AI tool adds waits for the person's OK, even when the tool asks to
  /// put it straight on the list.
  public var agentTasksNeedOK: Bool
  /// The cloud storage this Mac keeps a copy of the library in, or `nil` when it keeps none.
  /// See `CloudStore`. Settings themselves are never copied there.
  public var cloud: CloudSettings?

  public init(
    userName: String = "",
    onboardedAt: Date? = nil,
    transcriptionModel: String = Settings.defaultTranscriptionModel,
    textModel: String = Settings.defaultTextModel,
    notesModel: String? = nil,
    language: String? = nil,
    apiBaseURL: String? = nil,
    smartFormatting: Bool = true,
    styles: [AppCategory: WritingStyle] = Settings.defaultStyles,
    shortcuts: [ShortcutAction: KeyCombo] = Settings.defaultShortcuts,
    microphoneID: String? = nil,
    playSounds: Bool = true,
    muteWhileDictating: Bool = true,
    showPill: Bool = true,
    launchAtLogin: Bool = false,
    keepDictationAudio: Bool = true,
    historyRetention: HistoryRetention = .forever,
    meetings: MeetingSettings = MeetingSettings(),
    agentTasksNeedOK: Bool = false,
    cloud: CloudSettings? = nil
  ) {
    self.userName = userName
    self.onboardedAt = onboardedAt
    self.transcriptionModel = transcriptionModel
    self.textModel = textModel
    self.notesModel = notesModel
    self.language = language
    self.apiBaseURL = apiBaseURL
    self.smartFormatting = smartFormatting
    self.styles = styles
    self.shortcuts = shortcuts
    self.microphoneID = microphoneID
    self.playSounds = playSounds
    self.muteWhileDictating = muteWhileDictating
    self.showPill = showPill
    self.launchAtLogin = launchAtLogin
    self.keepDictationAudio = keepDictationAudio
    self.historyRetention = historyRetention
    self.meetings = meetings
    self.agentTasksNeedOK = agentTasksNeedOK
    self.cloud = cloud
  }

  /// Writes the text while the person speaks, so it is ready about a second after they stop.
  /// Files (a retry, a meeting) go to `gpt-transcribe`, which it stands in for.
  public static let defaultTranscriptionModel = "gpt-live-transcribe"
  public static let defaultTextModel = "gpt-6-luna"
  /// Models offered in pickers. The fields stay free-text so any model works.
  public static let suggestedTranscriptionModels = [
    "gpt-live-transcribe", "gpt-transcribe", "whisper-1",
    "grok-voice-transcribe-2.0",
    "gemini-3.5-transcribe",
  ]
  public static let suggestedTextModels = [
    "gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol", "gpt-6.2-astra",
    "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5",
    "grok-4.3", "grok-4.20-0309-non-reasoning", "grok-4.7",
    "gemini-3.5-flash-lite", "gemini-4-hydrogen", "gemini-4-carbon",
    "claude-code/haiku", "claude-code/sonnet", "codex",
  ]

  /// The company the transcription model belongs to. Anthropic turns no speech into text, so a
  /// Claude name here goes to the OpenAI server like any other name it does not know.
  public var transcriptionProvider: AIProvider {
    let provider = AIProvider(model: transcriptionModel)
    return provider.transcribes ? provider : .openAI
  }

  /// The model that writes meeting notes and answers questions about a meeting.
  public var meetingTextModel: String { notesModel ?? textModel }

  /// The company whose API the text model is asked at, or `nil` when a tool on this Mac does
  /// the text work and no key is needed for it.
  public var textProvider: AIProvider? { Settings.apiProvider(textModel) }

  /// The company whose API the meeting notes model is asked at, or `nil` for a tool on this Mac.
  public var notesProvider: AIProvider? { Settings.apiProvider(meetingTextModel) }

  /// The companies whose keys the chosen models need.
  public var providersInUse: Set<AIProvider> {
    Set([transcriptionProvider] + [textProvider, notesProvider].compactMap { $0 })
  }

  private static func apiProvider(_ model: String) -> AIProvider? {
    LocalAgent(model: model) == nil ? AIProvider(model: model) : nil
  }

  public static let defaultStyles: [AppCategory: WritingStyle] = [
    .personalMessages: .casual,
    .workMessages: .casual,
    .email: .formal,
    .other: .formal,
  ]

  public static let defaultShortcuts: [ShortcutAction: KeyCombo] = [
    .pushToTalk: KeyCombo(modifiers: [.function]),
    .handsFree: KeyCombo(keyCode: KeyCombo.KeyCode.space, modifiers: [.function]),
    .commandMode: KeyCombo(modifiers: [.function, .control]),
    .pasteLast: KeyCombo(keyCode: KeyCombo.KeyCode.v, modifiers: [.control, .command]),
    .toggleMeeting: KeyCombo(keyCode: KeyCombo.KeyCode.m, modifiers: [.control, .option]),
  ]

  public var isOnboarded: Bool { onboardedAt != nil }

  public func style(for category: AppCategory) -> WritingStyle {
    styles[category] ?? Settings.defaultStyles[category] ?? .formal
  }

  public func shortcut(for action: ShortcutAction) -> KeyCombo? {
    shortcuts[action]
  }

  private enum CodingKeys: String, CodingKey {
    case userName, onboardedAt, transcriptionModel, textModel, notesModel, language, apiBaseURL
    case smartFormatting, styles
    case shortcuts
    case microphoneID, playSounds, muteWhileDictating, showPill, launchAtLogin, keepDictationAudio
    case historyRetention, meetings
    case agentTasksNeedOK
    case cloud
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = Settings()
    userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? d.userName
    onboardedAt = try c.decodeIfPresent(Date.self, forKey: .onboardedAt)
    transcriptionModel =
      try c.decodeIfPresent(String.self, forKey: .transcriptionModel) ?? d.transcriptionModel
    textModel = try c.decodeIfPresent(String.self, forKey: .textModel) ?? d.textModel
    notesModel = try c.decodeIfPresent(String.self, forKey: .notesModel)
    language = try c.decodeIfPresent(String.self, forKey: .language)
    apiBaseURL = try c.decodeIfPresent(String.self, forKey: .apiBaseURL)
    smartFormatting = try c.decodeIfPresent(Bool.self, forKey: .smartFormatting) ?? d.smartFormatting
    // Written as plain string-keyed objects (see `encode`). A kind of app or an action the file
    // does not name keeps its default.
    styles = d.styles
    for (key, style) in try c.decodeIfPresent([String: WritingStyle].self, forKey: .styles) ?? [:] {
      if let category = AppCategory(rawValue: key) { styles[category] = style }
    }
    shortcuts = d.shortcuts
    for (key, combo) in try c.decodeIfPresent([String: KeyCombo].self, forKey: .shortcuts) ?? [:] {
      if let action = ShortcutAction(rawValue: key) { shortcuts[action] = combo }
    }
    microphoneID = try c.decodeIfPresent(String.self, forKey: .microphoneID)
    playSounds = try c.decodeIfPresent(Bool.self, forKey: .playSounds) ?? d.playSounds
    muteWhileDictating =
      try c.decodeIfPresent(Bool.self, forKey: .muteWhileDictating) ?? d.muteWhileDictating
    showPill = try c.decodeIfPresent(Bool.self, forKey: .showPill) ?? d.showPill
    launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
    keepDictationAudio = try c.decodeIfPresent(Bool.self, forKey: .keepDictationAudio) ?? d.keepDictationAudio
    historyRetention =
      try c.decodeIfPresent(HistoryRetention.self, forKey: .historyRetention) ?? d.historyRetention
    meetings = try c.decodeIfPresent(MeetingSettings.self, forKey: .meetings) ?? d.meetings
    agentTasksNeedOK = try c.decodeIfPresent(Bool.self, forKey: .agentTasksNeedOK) ?? d.agentTasksNeedOK
    cloud = try c.decodeIfPresent(CloudSettings.self, forKey: .cloud)
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(userName, forKey: .userName)
    try c.encodeIfPresent(onboardedAt, forKey: .onboardedAt)
    try c.encode(transcriptionModel, forKey: .transcriptionModel)
    try c.encode(textModel, forKey: .textModel)
    try c.encodeIfPresent(notesModel, forKey: .notesModel)
    try c.encodeIfPresent(language, forKey: .language)
    try c.encodeIfPresent(apiBaseURL, forKey: .apiBaseURL)
    try c.encode(smartFormatting, forKey: .smartFormatting)
    // Written as plain string-keyed objects so the JSON stays readable.
    try c.encode(
      Dictionary(uniqueKeysWithValues: styles.map { ($0.key.rawValue, $0.value) }),
      forKey: .styles
    )
    try c.encode(
      Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) }),
      forKey: .shortcuts
    )
    try c.encodeIfPresent(microphoneID, forKey: .microphoneID)
    try c.encode(playSounds, forKey: .playSounds)
    try c.encode(muteWhileDictating, forKey: .muteWhileDictating)
    try c.encode(showPill, forKey: .showPill)
    try c.encode(launchAtLogin, forKey: .launchAtLogin)
    try c.encode(keepDictationAudio, forKey: .keepDictationAudio)
    try c.encode(historyRetention, forKey: .historyRetention)
    try c.encode(meetings, forKey: .meetings)
    try c.encode(agentTasksNeedOK, forKey: .agentTasksNeedOK)
    try c.encodeIfPresent(cloud, forKey: .cloud)
  }
}

/// A bucket in cloud storage the user owns, that speaks the S3 API: Cloudflare R2, Amazon S3,
/// Backblaze B2 and others. The secret half of the access key is not here: it is in the
/// `SecretStore`, saved for `endpointHost`.
public struct CloudSettings: Codable, Sendable, Equatable {
  /// The storage service's address, such as `https://<account>.r2.cloudflarestorage.com`
  /// or `https://s3.us-east-1.amazonaws.com`. Must be `https://`, except for this computer
  /// (`http://localhost`, `http://127.0.0.1`).
  public var endpoint: String
  /// The bucket's name.
  public var bucket: String
  /// The region the requests are signed for. `auto` for Cloudflare R2.
  public var region: String
  /// The public half of the access key (the "access key ID").
  public var accessKeyID: String
  /// Whether every file is locked with the user's passphrase before it leaves this Mac. The
  /// passphrase is in the `SecretStore`.
  public var locked: Bool
  /// The address of the user's own Spaces server (a Cloudflare Worker from `apps/cloud`, in
  /// their own Cloudflare account, bound to this bucket), such as
  /// `https://spaces-cloud.example.workers.dev`. `nil` when none is connected. It serves share
  /// links and lets AI tools read the library remotely. Its password is in the `SecretStore`,
  /// saved for its host.
  public var serverURL: String?

  public init(
    endpoint: String,
    bucket: String,
    region: String = "auto",
    accessKeyID: String,
    locked: Bool,
    serverURL: String? = nil
  ) {
    self.endpoint = endpoint
    self.bucket = bucket
    self.region = region
    self.accessKeyID = accessKeyID
    self.locked = locked
    self.serverURL = serverURL
  }

  /// `serverURL` as a usable `https://` address with no path, query or trailing slash, or `nil`
  /// when no server is set. Throws `SpacesError.cloud` when it is set but not usable.
  public func server() throws -> URL? {
    guard let serverURL else { return nil }
    return try CloudSettings.serverAddress(serverURL)
  }

  /// `text` as the address of a Spaces server: `https://` with a host name, and nothing after
  /// it but an optional trailing slash. Throws `SpacesError.cloud` otherwise.
  public static func serverAddress(_ text: String) throws -> URL {
    var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https",
      let host = url.host, !host.isEmpty, url.path.isEmpty, url.query == nil, url.fragment == nil,
      url.user == nil, url.password == nil
    else {
      throw SpacesError.cloud(
        "The server address must look like https://spaces-cloud.example.workers.dev, with nothing after it."
      )
    }
    return url
  }

  /// A new password for the user's own Spaces server: 64 random hex digits. The server refuses
  /// a shorter one.
  public static func newServerToken() -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
  }

  /// `endpoint` as a usable address, without a trailing slash. Throws `SpacesError.cloud`
  /// when it is not one (see `endpoint`).
  public func endpointURL() throws -> URL {
    var text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") { text.removeLast() }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
      let host = url.host?.lowercased(), !host.isEmpty, url.query == nil, url.fragment == nil,
      url.user == nil, url.password == nil
    else {
      throw SpacesError.cloud("The storage address is not a web address. It looks like https://example.com.")
    }
    let local = host == "localhost" || host == "127.0.0.1"
    guard scheme == "https" || (scheme == "http" && local) else {
      throw SpacesError.cloud("The storage address must start with https://.")
    }
    // Some services show the address with the bucket's name on the end. Taken as it is, it
    // would put the library in a folder inside the bucket.
    guard url.path.isEmpty else {
      throw SpacesError.cloud(
        "Leave the bucket's name and anything after the host off the storage address."
      )
    }
    return url
  }

  /// The host name of `endpoint` in lower case, with its port when the address names one
  /// (`localhost:9000`): the server the secret key is saved for and sent to. The port keeps a
  /// storage server on this computer apart from an AI server on it. Throws like `endpointURL()`.
  public func endpointHost() throws -> String {
    let url = try endpointURL()
    let host = url.host!.lowercased()
    return url.port.map { "\(host):\($0)" } ?? host
  }
}

public struct MeetingSettings: Codable, Sendable, Equatable {
  /// Record what the computer plays (the other people on a call) as well as the microphone. macOS only.
  public var captureSystemAudio: Bool
  /// Write AI notes (summary, decisions, action items) when a recording ends.
  public var autoSummarize: Bool
  /// Keep the audio files after the transcript is made.
  public var keepAudio: Bool
  /// Offer to record when a call on the calendar starts, and give a meeting recorded during one
  /// the event's title and the names of the people invited. Needs calendar access. macOS only.
  public var offerCalendarMeetings: Bool

  public init(
    captureSystemAudio: Bool = true,
    autoSummarize: Bool = true,
    keepAudio: Bool = true,
    offerCalendarMeetings: Bool = false
  ) {
    self.captureSystemAudio = captureSystemAudio
    self.autoSummarize = autoSummarize
    self.keepAudio = keepAudio
    self.offerCalendarMeetings = offerCalendarMeetings
  }

  private enum CodingKeys: String, CodingKey {
    case captureSystemAudio, autoSummarize, keepAudio, offerCalendarMeetings
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    captureSystemAudio = try c.decodeIfPresent(Bool.self, forKey: .captureSystemAudio) ?? true
    autoSummarize = try c.decodeIfPresent(Bool.self, forKey: .autoSummarize) ?? true
    keepAudio = try c.decodeIfPresent(Bool.self, forKey: .keepAudio) ?? true
    offerCalendarMeetings = try c.decodeIfPresent(Bool.self, forKey: .offerCalendarMeetings) ?? false
  }
}

public enum HistoryRetention: String, Codable, Sendable, CaseIterable {
  case forever, month, week, day, never

  /// Entries older than this many seconds are removed. `nil` keeps everything; `0` keeps nothing.
  public var maxAge: TimeInterval? {
    switch self {
    case .forever: nil
    case .month: 30 * 86_400
    case .week: 7 * 86_400
    case .day: 86_400
    case .never: 0
    }
  }

  public var label: String {
    switch self {
    case .forever: "Forever"
    case .month: "30 days"
    case .week: "7 days"
    case .day: "24 hours"
    case .never: "Don't keep history"
    }
  }
}

// MARK: - Style

/// The kind of app the user is dictating into. Decides which writing style applies.
public enum AppCategory: String, Codable, Sendable, CaseIterable, Hashable {
  case personalMessages, workMessages, email, other

  public var label: String {
    switch self {
    case .personalMessages: "Personal messages"
    case .workMessages: "Work messages"
    case .email: "Email"
    case .other: "Everything else"
    }
  }
}

public enum WritingStyle: String, Codable, Sendable, CaseIterable, Hashable {
  case formal, casual, veryCasual

  public var label: String {
    switch self {
    case .formal: "Formal"
    case .casual: "Casual"
    case .veryCasual: "Very casual"
    }
  }

  /// One line shown under the label.
  public var summary: String {
    switch self {
    case .formal: "Caps + punctuation"
    case .casual: "Caps + less punctuation"
    case .veryCasual: "No caps + less punctuation"
    }
  }

  /// A sample of how the same sentence comes out in this style.
  public var example: String {
    switch self {
    case .formal: "Hey, are you free for lunch tomorrow? Let's do 12 if that works for you."
    case .casual: "Hey are you free for lunch tomorrow? Let's do 12 if that works for you"
    case .veryCasual: "hey are you free for lunch tomorrow? let's do 12 if that works for you"
    }
  }
}

// MARK: - Shortcuts

public enum ShortcutAction: String, Codable, Sendable, CaseIterable, Hashable {
  /// Hold to dictate, release to insert.
  case pushToTalk
  /// Press once to start dictating, press again to stop.
  case handsFree
  /// Hold, speak an instruction, and the selected text is rewritten.
  case commandMode
  /// Paste the most recent dictation again.
  case pasteLast
  /// Start or stop a meeting recording.
  case toggleMeeting

  public var label: String {
    switch self {
    case .pushToTalk: "Push to talk"
    case .handsFree: "Hands-free mode"
    case .commandMode: "Command mode"
    case .pasteLast: "Paste last transcript"
    case .toggleMeeting: "Start or stop meeting recording"
    }
  }

  public var help: String {
    switch self {
    case .pushToTalk: "Hold to dictate. Release to insert the text."
    case .handsFree: "Press once to start dictating. Press again to stop."
    case .commandMode:
      "Select text, hold, and say how to change it. A snippet can hold a command you use often."
    case .pasteLast: "Insert your most recent dictation again."
    case .toggleMeeting: "Record a meeting from anywhere."
    }
  }
}

/// A keyboard shortcut: an optional key plus modifiers. A combo with no key is
/// "modifiers only" (for example holding fn).
public struct KeyCombo: Codable, Sendable, Hashable {
  /// macOS virtual key code (`kVK_*`), or `nil` for a modifiers-only combo.
  public var keyCode: UInt16?
  public var modifiers: Set<Modifier>

  public init(keyCode: UInt16? = nil, modifiers: Set<Modifier> = []) {
    self.keyCode = keyCode
    self.modifiers = modifiers
  }

  public enum Modifier: String, Codable, Sendable, Hashable, CaseIterable {
    case function, control, option, shift, command

    public var symbol: String {
      switch self {
      case .function: "fn"
      case .control: "⌃"
      case .option: "⌥"
      case .shift: "⇧"
      case .command: "⌘"
      }
    }
  }

  /// The few virtual key codes the defaults need.
  public enum KeyCode {
    public static let space: UInt16 = 49
    public static let v: UInt16 = 9
    public static let m: UInt16 = 46
    public static let escape: UInt16 = 53
  }

  public var isEmpty: Bool { keyCode == nil && modifiers.isEmpty }
  public var isModifiersOnly: Bool { keyCode == nil && !modifiers.isEmpty }

  /// Modifiers in the order they are shown: fn ⌃ ⌥ ⇧ ⌘.
  public var orderedModifiers: [Modifier] {
    Modifier.allCases.filter(modifiers.contains)
  }
}

// MARK: - Dictionary and snippets

/// A word or phrase the transcriber should spell the user's way.
public struct DictionaryWord: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  /// The correct spelling, e.g. "Kubernetes".
  public var text: String
  /// Optional misheard form to replace, e.g. "cooper netties". When set, the
  /// entry also acts as a find-and-replace rule on the transcript.
  public var replaces: String?
  public var createdAt: Date

  public init(id: UUID = UUID(), text: String, replaces: String? = nil, createdAt: Date = Date()) {
    self.id = id
    self.text = text
    self.replaces = replaces
    self.createdAt = createdAt
  }
}

/// A voice shortcut: say the trigger, get the expansion.
public struct Snippet: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  /// What the user says, e.g. "my calendar link".
  public var trigger: String
  /// What gets inserted, e.g. "https://cal.com/me".
  public var expansion: String
  public var createdAt: Date

  public init(id: UUID = UUID(), trigger: String, expansion: String, createdAt: Date = Date()) {
    self.id = id
    self.trigger = trigger
    self.expansion = expansion
    self.createdAt = createdAt
  }
}

// MARK: - Dictation

public enum DictationMode: String, Codable, Sendable {
  case dictation, command
}

/// One finished (or failed) dictation, as kept in history.
public struct Dictation: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var createdAt: Date
  public var mode: DictationMode
  /// What the transcriber heard, before any clean-up.
  public var rawText: String
  /// The final text that was inserted.
  public var text: String
  /// Length of the audio in seconds.
  public var duration: TimeInterval
  /// Name of the app the text went into, when known.
  public var appName: String?
  public var bundleID: String?
  /// File name of the kept audio inside the library's dictation audio folder.
  public var audioFile: String?
  /// Set when processing failed. `text` is then empty and the audio is kept for a retry.
  public var failure: String?
  /// For a failed command: the text that was selected when the command was spoken, so a retry
  /// changes that same text. An empty string means nothing was selected. `nil` on every other
  /// entry.
  public var selection: String?
  /// How long each step took, from letting go of the key to the text being typed. Numbers
  /// only: nothing that was said.
  public var timing: Timing?

  /// How long the steps of one dictation took, in thousandths of a second. A step that did
  /// not happen (no clean-up was asked for, the text was not inserted) is `nil`.
  public struct Timing: Codable, Sendable, Hashable {
    /// How the words were turned into text.
    public var path: Path?
    /// From letting go of the key to a finished audio file. `nil` for a retry.
    public var captureMs: Int?
    /// Sending the audio and waiting for the transcript.
    public var transcribeMs: Int?
    /// The language model's tidying (or, for a command, its answer). `nil` when it was not asked.
    public var cleanUpMs: Int?
    /// Putting the text into the app in front.
    public var insertMs: Int?
    /// From letting go of the key (or from starting a retry) to the text being typed. More
    /// than the sum of the steps: reading settings and saving the history entry sit in between.
    public var totalMs: Int?

    public enum Path: String, Codable, Sendable, Hashable {
      /// The finished recording was uploaded as a file.
      case file
      /// The sound was sent while the person was still speaking.
      case live
    }

    public init(
      path: Path? = nil,
      captureMs: Int? = nil,
      transcribeMs: Int? = nil,
      cleanUpMs: Int? = nil,
      insertMs: Int? = nil,
      totalMs: Int? = nil
    ) {
      self.path = path
      self.captureMs = captureMs
      self.transcribeMs = transcribeMs
      self.cleanUpMs = cleanUpMs
      self.insertMs = insertMs
      self.totalMs = totalMs
    }
  }

  public init(
    id: UUID = UUID(),
    createdAt: Date = Date(),
    mode: DictationMode = .dictation,
    rawText: String,
    text: String,
    duration: TimeInterval,
    appName: String? = nil,
    bundleID: String? = nil,
    audioFile: String? = nil,
    failure: String? = nil,
    selection: String? = nil,
    timing: Timing? = nil
  ) {
    self.id = id
    self.createdAt = createdAt
    self.mode = mode
    self.rawText = rawText
    self.text = text
    self.duration = duration
    self.appName = appName
    self.bundleID = bundleID
    self.audioFile = audioFile
    self.failure = failure
    self.selection = selection
    self.timing = timing
  }

  public var wordCount: Int { text.split(whereSeparator: \.isWhitespace).count }
  public var failed: Bool { failure != nil }
}

/// Where a dictation is going. Lets the engine pick a writing style.
public struct DictationContext: Sendable, Equatable {
  public var appName: String?
  public var bundleID: String?
  public var category: AppCategory

  public init(appName: String? = nil, bundleID: String? = nil, category: AppCategory = .other) {
    self.appName = appName
    self.bundleID = bundleID
    self.category = category
  }
}

/// Numbers shown on the home screen.
public struct DictationStats: Sendable, Equatable {
  public var totalWords: Int
  /// Average speaking speed across history, words per minute.
  public var wordsPerMinute: Int
  /// Consecutive days with at least one dictation, ending today or yesterday.
  public var dayStreak: Int
  public var dictationCount: Int

  public init(totalWords: Int = 0, wordsPerMinute: Int = 0, dayStreak: Int = 0, dictationCount: Int = 0) {
    self.totalWords = totalWords
    self.wordsPerMinute = wordsPerMinute
    self.dayStreak = dayStreak
    self.dictationCount = dictationCount
  }

  public init(_ dictations: [Dictation]) {
    let calendar = Calendar.current
    let done = dictations.filter { !$0.failed }
    let words = done.reduce(0) { $0 + $1.wordCount }
    let seconds = done.reduce(0.0) { $0 + $1.duration }
    let days = Set(done.map { calendar.startOfDay(for: $0.createdAt) })
    var streak = 0
    var day = calendar.startOfDay(for: Date())
    if !days.contains(day), let yesterday = calendar.date(byAdding: .day, value: -1, to: day) {
      day = yesterday
    }
    while days.contains(day) {
      streak += 1
      guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
      day = previous
    }
    self.init(
      totalWords: words,
      wordsPerMinute: seconds > 0 ? Int((Double(words) / (seconds / 60)).rounded()) : 0,
      dayStreak: streak,
      dictationCount: done.count
    )
  }
}

// MARK: - Meetings

public enum Speaker: Codable, Sendable, Hashable {
  /// The microphone: the person using the app.
  case me
  /// The computer's audio, when its voices were not told apart: everyone else on the call.
  case others
  /// One person: a voice told apart on the computer's audio ("Speaker 1", "Speaker 2"… until
  /// it has a name), or a name someone gave a speaker.
  case named(String)

  /// The label of a voice told apart that has no name yet: "Speaker 1" for `number` 1.
  public static func unnamed(_ number: Int) -> Speaker { .named("Speaker \(number)") }

  /// The number of a voice that has no name yet, as in `unnamed`. `nil` for any other speaker.
  public var unnamedNumber: Int? {
    guard case .named(let name) = self, name.hasPrefix("Speaker "),
      let number = Int(name.dropFirst("Speaker ".count)), number > 0, Speaker.unnamed(number) == self
    else { return nil }
    return number
  }

  public var label: String {
    switch self {
    case .me: "Me"
    case .others: "Others"
    case .named(let name): name
    }
  }

  public init(from decoder: any Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    switch raw {
    case "me": self = .me
    case "others": self = .others
    default: self = .named(raw)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .me: try c.encode("me")
    case .others: try c.encode("others")
    case .named(let name): try c.encode(name)
    }
  }
}

public struct TranscriptSegment: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var speaker: Speaker
  /// Seconds from the start of the recording.
  public var start: TimeInterval
  public var end: TimeInterval
  public var text: String

  public init(id: UUID = UUID(), speaker: Speaker, start: TimeInterval, end: TimeInterval, text: String) {
    self.id = id
    self.speaker = speaker
    self.start = start
    self.end = end
    self.text = text
  }
}

public struct ActionItem: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var text: String
  public var owner: String?
  public var done: Bool

  public init(id: UUID = UUID(), text: String, owner: String? = nil, done: Bool = false) {
    self.id = id
    self.text = text
    self.owner = owner
    self.done = done
  }
}

/// Notes the language model writes from a transcript.
public struct MeetingNotes: Codable, Sendable, Hashable {
  public var summary: String
  public var keyPoints: [String]
  public var decisions: [String]
  public var actionItems: [ActionItem]

  public init(
    summary: String = "",
    keyPoints: [String] = [],
    decisions: [String] = [],
    actionItems: [ActionItem] = []
  ) {
    self.summary = summary
    self.keyPoints = keyPoints
    self.decisions = decisions
    self.actionItems = actionItems
  }
}

public enum MeetingStatus: String, Codable, Sendable {
  case recording, processing, ready, failed
}

public struct Meeting: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var title: String
  public var startedAt: Date
  public var endedAt: Date?
  public var status: MeetingStatus
  /// Why processing failed, when `status == .failed`.
  public var failure: String?
  public var segments: [TranscriptSegment]
  /// AI notes. `nil` until they have been generated.
  public var notes: MeetingNotes?
  /// Free-form Markdown written by the user or by an agent.
  public var userNotes: String
  public var tags: [String]
  /// Names of the other people invited to the calendar event the meeting was recorded during.
  /// Empty when there was no such event.
  public var attendees: [String]
  /// The share link of this meeting's notes, while it is shared. See `CloudStore.share`.
  public var share: MeetingShare?

  public init(
    id: UUID = UUID(),
    title: String,
    startedAt: Date = Date(),
    endedAt: Date? = nil,
    status: MeetingStatus = .recording,
    failure: String? = nil,
    segments: [TranscriptSegment] = [],
    notes: MeetingNotes? = nil,
    userNotes: String = "",
    tags: [String] = [],
    attendees: [String] = [],
    share: MeetingShare? = nil
  ) {
    self.id = id
    self.title = title
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.status = status
    self.failure = failure
    self.segments = segments
    self.notes = notes
    self.userNotes = userNotes
    self.tags = tags
    self.attendees = attendees
    self.share = share
  }

  public var duration: TimeInterval {
    if let endedAt { return endedAt.timeIntervalSince(startedAt) }
    return segments.map(\.end).max() ?? 0
  }

  /// A time as whole seconds, safe for any number a file or a server may hold
  /// (negative, huge or not a number), so a bad time can never crash a caller.
  public static func wholeSeconds(_ time: TimeInterval) -> Int {
    guard time.isFinite else { return 0 }
    return Int(min(max(time, 0), 359_999))
  }

  /// The transcript as plain text, one line per segment: `[mm:ss] Speaker: text`.
  public var transcriptText: String {
    segments.sorted { $0.start < $1.start }.map { segment in
      let total = Meeting.wholeSeconds(segment.start)
      let stamp = String(format: "%02d:%02d", total / 60, total % 60)
      return "[\(stamp)] \(segment.speaker.label): \(segment.text)"
    }.joined(separator: "\n")
  }

  /// The meeting as a Markdown document: title, date, attendees, summary, key points,
  /// decisions, action items, the user's notes and the transcript. Times are in the
  /// device's time zone.
  public func markdown() -> String {
    let dateFormat = DateFormatter()
    dateFormat.locale = Locale(identifier: "en_US_POSIX")
    dateFormat.dateFormat = "yyyy-MM-dd HH:mm"
    var lines = ["# \(title)", ""]
    var facts = ["**Date:** \(dateFormat.string(from: startedAt))"]
    if duration > 0 { facts.append("**Length:** \(max(1, Meeting.wholeSeconds(duration + 30) / 60)) min") }
    if !tags.isEmpty { facts.append("**Tags:** \(tags.joined(separator: ", "))") }
    if !attendees.isEmpty {
      // Names come from calendar invites: one line each, so a name can never add lines here.
      let names = attendees.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }
      facts.append("**Attendees:** \(names.joined(separator: ", "))")
    }
    lines.append(facts.joined(separator: "  \n"))
    func section(_ heading: String, _ body: [String]) {
      guard !body.isEmpty else { return }
      lines += ["", "## \(heading)", ""] + body
    }
    if let notes {
      if !notes.summary.isEmpty { section("Summary", [notes.summary]) }
      section("Key points", notes.keyPoints.map { "- \($0)" })
      section("Decisions", notes.decisions.map { "- \($0)" })
      section(
        "Action items",
        notes.actionItems.map { item in
          "- [\(item.done ? "x" : " ")] \(item.text)" + (item.owner.map { " (\($0))" } ?? "")
        }
      )
    }
    if !userNotes.isEmpty { section("My notes", [userNotes]) }
    if !segments.isEmpty { section("Transcript", [transcriptText]) }
    return lines.joined(separator: "\n") + "\n"
  }

  private enum CodingKeys: String, CodingKey {
    case id, title, startedAt, endedAt, status, failure, segments, notes, userNotes, tags, attendees
    case share
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled meeting"
    startedAt = try c.decode(Date.self, forKey: .startedAt)
    endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
    status = try c.decodeIfPresent(MeetingStatus.self, forKey: .status) ?? .ready
    failure = try c.decodeIfPresent(String.self, forKey: .failure)
    segments = try c.decodeIfPresent([TranscriptSegment].self, forKey: .segments) ?? []
    notes = try c.decodeIfPresent(MeetingNotes.self, forKey: .notes)
    userNotes = try c.decodeIfPresent(String.self, forKey: .userNotes) ?? ""
    tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    attendees = try c.decodeIfPresent([String].self, forKey: .attendees) ?? []
    share = try c.decodeIfPresent(MeetingShare.self, forKey: .share)
  }
}

extension Meeting {
  /// The `failure` of a meeting whose last part was lost for good when the app closed during
  /// the recording. Nothing can bring it back, so the meeting is settled as it is.
  public static let partLostFailure =
    "The app closed while this meeting was being recorded. The last part could not be saved."
  /// How the `failure` of a meeting whose notes could not be written starts; the reason
  /// follows. Trying again writes the notes from the transcript, with no audio.
  public static let notesFailurePrefix = "The notes could not be written."

  /// Whether the meeting is finished and needs nothing that only the Mac that recorded it
  /// has: it is ready, and has no failure, or one that trying again fixes without audio (or
  /// that cannot be fixed). Only such a meeting is copied to cloud storage or shared.
  public var isSettled: Bool {
    guard status == .ready else { return false }
    guard let failure else { return true }
    return failure == Meeting.partLostFailure || failure.hasPrefix(Meeting.notesFailurePrefix)
  }
}

/// A meeting's notes published as a read-only page on the user's own Spaces server.
public struct MeetingShare: Codable, Sendable, Hashable {
  /// The secret part of the link, 32 letters, digits, `-` or `_`. The page is
  /// `<server>/s/<token>`, and its content is `shared/<token>.json` in the bucket.
  public var token: String
  /// When the page was last written.
  public var sharedAt: Date

  public init(token: String, sharedAt: Date) {
    self.token = token
    self.sharedAt = sharedAt
  }

  /// A new random token.
  public static func newToken() -> String {
    var generator = SystemRandomNumberGenerator()
    let bytes = (0..<24).map { _ in UInt8.random(in: 0...255, using: &generator) }
    return Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
  }
}

// MARK: - Agents

/// An AI tool (Claude Code, Codex, Cursor…) that uses Spaces through `spaces mcp`.
///
/// Each `spaces mcp` server keeps one while it runs, and leaves it behind for a day after it
/// stops. It says who the tool is and when it was last used, never anything from the library.
public struct AgentSession: Codable, Sendable, Identifiable, Hashable {
  /// The process ID of the `spaces mcp` server. One session per server.
  public var pid: Int32
  /// Who the tool says it is.
  public var client: AgentClient
  public var startedAt: Date
  /// When the tool last read or changed something. Saved at most about every 30 seconds.
  public var lastActiveAt: Date
  /// The name of the tool it called last, such as `meetings_search`.
  public var lastTool: String?
  /// When the server stopped, or `nil` while it runs. A server that was stopped without
  /// warning is read back as stopped at `lastActiveAt`.
  public var endedAt: Date?

  /// How long a session is kept after its server stopped.
  public static let keptFor: TimeInterval = 86_400

  public var id: Int32 { pid }
  /// Whether the server is still running, so the tool can use Spaces right now.
  public var isConnected: Bool { endedAt == nil }

  public init(
    pid: Int32,
    client: AgentClient,
    startedAt: Date = Date(),
    lastActiveAt: Date? = nil,
    lastTool: String? = nil,
    endedAt: Date? = nil
  ) {
    self.pid = pid
    self.client = client
    self.startedAt = startedAt
    self.lastActiveAt = lastActiveAt ?? startedAt
    self.lastTool = lastTool
    self.endedAt = endedAt
  }
}

/// How an MCP client names itself, such as `claude-code` 2.1.0. It is not checked: use it
/// only to show people which tool it is.
public struct AgentClient: Codable, Sendable, Hashable {
  /// The client's own name for itself. Empty when it gave none.
  public var name: String
  /// A name for people, when the client gave one.
  public var title: String?
  public var version: String?

  public init(name: String, title: String? = nil, version: String? = nil) {
    self.name = name
    self.title = title
    self.version = version
  }
}

extension Meeting {
  /// The most characters a speaker's name may have.
  public static let longestSpeakerName = 60

  /// A name someone typed for a speaker, tidied: one line, no white space around it. `nil` when
  /// nothing is left, when it is longer than `longestSpeakerName`, or when it is "Me" or
  /// "Others", which stand for the person recording and for everyone else.
  public static func speakerName(_ text: String) -> String? {
    let name = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    guard !name.isEmpty, name.count <= longestSpeakerName,
      !["me", "others"].contains(name.lowercased())
    else { return nil }
    return name
  }

  /// Gives `speaker` the name `name` (see `speakerName`) everywhere in this meeting: every line
  /// they said and every action item they own. A name another speaker already has makes the
  /// two one speaker. "Me" is the person recording and keeps that name. Returns whether
  /// anything changed.
  @discardableResult
  public mutating func renameSpeaker(_ speaker: Speaker, to name: String) -> Bool {
    guard speaker != .me, let name = Meeting.speakerName(name), speaker != .named(name) else { return false }
    var changed = false
    for index in segments.indices where segments[index].speaker == speaker {
      segments[index].speaker = .named(name)
      changed = true
    }
    for index in notes?.actionItems.indices ?? 0..<0 where notes?.actionItems[index].owner == speaker.label {
      notes?.actionItems[index].owner = name
      changed = true
    }
    return changed
  }
}

// MARK: - Languages

public struct SpokenLanguage: Sendable, Hashable, Identifiable {
  /// ISO 639-1 code.
  public var code: String
  public var name: String
  public var id: String { code }

  public static let all: [SpokenLanguage] = [
    ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("hi", "Hindi"),
    ("pt", "Portuguese"), ("it", "Italian"), ("nl", "Dutch"), ("ja", "Japanese"), ("ko", "Korean"),
    ("zh", "Chinese"), ("ar", "Arabic"), ("ru", "Russian"), ("tr", "Turkish"), ("pl", "Polish"),
    ("sv", "Swedish"), ("da", "Danish"), ("nb", "Norwegian"), ("fi", "Finnish"), ("id", "Indonesian"),
    ("vi", "Vietnamese"), ("th", "Thai"), ("uk", "Ukrainian"), ("he", "Hebrew"), ("el", "Greek"),
    ("cs", "Czech"), ("ro", "Romanian"), ("hu", "Hungarian"), ("bn", "Bengali"), ("ta", "Tamil"),
    ("te", "Telugu"), ("mr", "Marathi"), ("gu", "Gujarati"), ("pa", "Punjabi"), ("ur", "Urdu"),
  ].map { SpokenLanguage(code: $0.0, name: $0.1) }
}

import SpacesDomain
import SpacesEngine
import SwiftUI

// MARK: - Section

/// Settings › Cloud: connect cloud storage the user owns, see how copying is going, sync now
/// or disconnect.
struct CloudStorageSettings: View {
  @Binding var dialog: SettingsDialog?

  @Environment(AppModel.self) private var model

  var body: some View {
    SetupParagraph(CloudCopy.intro)
    PageSection("Storage") {
      Card(padding: 0) {
        if let cloud = model.settings.cloud {
          CloudConnectedRows(cloud: cloud, dialog: $dialog)
        } else {
          SettingRow(CloudCopy.notConnectedTitle, description: CloudCopy.notConnectedDetail) {
            Button("Connect storage") { dialog = .connectCloud }
              .buttonStyle(.spaces(.primary, size: .small))
          }
        }
      }
    }
    if let cloud = model.settings.cloud {
      CloudServerSettings(cloud: cloud, dialog: $dialog)
    }
    PageSection("How it works") {
      Card {
        VStack(alignment: .leading, spacing: Spaces.Space.l) {
          ForEach(CloudCopy.facts, id: \.title) { fact in
            SetupFact(fact.symbol, title: fact.title, detail: fact.detail)
          }
        }
      }
      SetupLink("Read the setup guide", url: SetupLinks.cloudGuide)
    }
  }
}

/// The rows of a connected bucket: which one, how copying is going, and the buttons.
private struct CloudConnectedRows: View {
  let cloud: SpacesDomain.CloudSettings
  @Binding var dialog: SettingsDialog?

  @Environment(AppModel.self) private var model

  var body: some View {
    VStack(alignment: .leading, spacing: Spaces.Space.xs) {
      HStack(spacing: Spaces.Space.s) {
        Text(cloud.bucket).spacesText(.bodyStrong)
        Badge(cloud.locked ? CloudCopy.lockedBadge : CloudCopy.notLockedBadge, tone: .neutral)
      }
      Text(CloudCopy.host(of: cloud))
        .spacesText(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .padding(.horizontal, SetupMetrics.rowInset)
    .padding(.vertical, Spaces.Space.l)
    SettingsDivider()
    TimelineView(.periodic(from: .now, by: 30)) { timeline in
      let status = CloudCopy.status(model.cloudSync, now: timeline.date)
      SettingRow(status.title, description: status.detail) {
        Button("Sync now") { model.syncCloudNow() }
          .buttonStyle(.spaces(.secondary, size: .small))
          .disabled(model.cloudSync.isSyncing)
      }
      .accessibilityElement(children: .contain)
    }
    SettingsDivider()
    SettingRow("Disconnect", description: CloudCopy.disconnectDetail) {
      Button("Disconnect…") { dialog = .disconnectCloud }
        .buttonStyle(.spaces(.ghost, size: .small))
        .accessibilityLabel("Disconnect cloud storage")
    }
  }
}

// MARK: - Connect dialog

/// The dialog the details of a bucket are typed into. Spaces checks the bucket before it saves
/// anything.
struct CloudConnectDialog: View {
  private let onClose: () -> Void

  @Environment(AppModel.self) private var model
  @State private var draft: CloudDraft
  @State private var error: String?
  @State private var isConnecting = false

  init(preview: SettingsPreview = SettingsPreview(), onClose: @escaping () -> Void) {
    self.onClose = onClose
    _draft = State(initialValue: preview.cloudDraft)
    _error = State(initialValue: preview.cloudError)
  }

  var body: some View {
    DialogCard(
      title: "Connect your storage",
      subtitle: CloudCopy.dialogSubtitle,
      width: 560,
      onClose: onClose
    ) {
      // Above the form, so it is in view even when the form scrolls.
      if let error {
        Banner(.error, title: "Could not connect", message: error)
      }
      // The whole form when it fits, and the same form in a scroll view in a small window.
      ViewThatFits(in: .vertical) {
        form
        ScrollView { form }
      }
    } footer: {
      SetupLink("Setup guide", url: SetupLinks.cloudGuide)
      Spacer()
      Button("Cancel", action: onClose).buttonStyle(.spaces())
      Button(isConnecting ? "Connecting…" : "Connect", action: connect)
        .buttonStyle(.spaces(.primary))
        .keyboardShortcut(.defaultAction)
        .disabled(isConnecting || !draft.isComplete)
    }
    .onChange(of: draft) { _, _ in error = nil }
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: Spaces.Space.l) {
      SpacesTextField(
        "Storage address",
        text: $draft.endpoint,
        placeholder: "https://example.r2.cloudflarestorage.com",
        error: draft.endpointError,
        focusOnAppear: true
      )
      .autocorrectionDisabled()
      HStack(alignment: .top, spacing: Spaces.Space.m) {
        SpacesTextField("Bucket name", text: $draft.bucket, placeholder: "spaces", error: draft.bucketError)
          .autocorrectionDisabled()
        VStack(alignment: .leading, spacing: Spaces.Space.xs) {
          SpacesTextField("Region", text: $draft.region, placeholder: "auto")
            .autocorrectionDisabled()
          Text(CloudCopy.regionHint).spacesText(.caption)
        }
        .frame(width: 168)
      }
      HStack(alignment: .top, spacing: Spaces.Space.m) {
        SpacesTextField("Access key ID", text: $draft.accessKeyID)
          .autocorrectionDisabled()
        SpacesTextField("Secret access key", text: $draft.secretKey, isSecure: true)
      }
      HStack(alignment: .top, spacing: Spaces.Space.m) {
        SpacesTextField(
          "Passphrase (optional)",
          text: $draft.passphrase,
          error: draft.passphraseError,
          isSecure: true
        )
        SpacesTextField(
          "Confirm passphrase",
          text: $draft.confirmation,
          error: draft.confirmationError,
          isSecure: true
        )
      }
      VStack(alignment: .leading, spacing: Spaces.Space.xs) {
        Text(CloudCopy.passphraseNote)
          .spacesText(.caption)
          .fixedSize(horizontal: false, vertical: true)
        HStack(alignment: .firstTextBaseline, spacing: Spaces.Space.s) {
          Image(systemName: "exclamationmark.triangle.fill")
            .spacesText(.caption, color: Spaces.Color.warning)
            .accessibilityHidden(true)
          Text(CloudCopy.passphraseWarning)
            .spacesText(.captionStrong)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
      }
    }
    .disabled(isConnecting)
  }

  private func connect() {
    guard !isConnecting, draft.isComplete else { return }
    isConnecting = true
    let draft = draft
    Task {
      do {
        try await model.connectCloud(
          draft.settings,
          secretKey: draft.trimmedSecret,
          passphrase: draft.passphraseToSave
        )
        onClose()
      } catch {
        self.error = error.localizedDescription
      }
      isConnecting = false
    }
  }
}

// MARK: - Logic

/// What has been typed into the connect dialog, and what is wrong with it. A field that is
/// still empty is not called wrong: the Connect button just stays off.
struct CloudDraft: Equatable, Sendable {
  var endpoint = ""
  var bucket = ""
  var region = "auto"
  var accessKeyID = ""
  var secretKey = ""
  var passphrase = ""
  var confirmation = ""

  /// The shortest passphrase taken.
  static let passphraseMinimum = 8

  var endpointError: String? {
    guard !trim(endpoint).isEmpty else { return nil }
    do {
      _ = try settings.endpointURL()
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  var bucketError: String? {
    trim(bucket).contains(where: { $0.isWhitespace || $0 == "/" })
      ? "A bucket name has no spaces or slashes." : nil
  }

  var passphraseError: String? {
    guard !passphrase.isEmpty, passphrase.count < Self.passphraseMinimum else { return nil }
    return "Use at least \(Self.passphraseMinimum) characters."
  }

  var confirmationError: String? {
    guard !confirmation.isEmpty, confirmation != passphrase else { return nil }
    return "The two passphrases are not the same."
  }

  /// Everything needed is there and nothing is wrong.
  var isComplete: Bool {
    let filled = [endpoint, bucket, region, accessKeyID, secretKey].allSatisfy { !trim($0).isEmpty }
    let errors = [endpointError, bucketError, passphraseError, confirmationError].compactMap(\.self)
    return filled && errors.isEmpty && confirmation == passphrase
  }

  /// The bucket, as it is saved. Whether it is locked is set from the bucket when it connects.
  var settings: SpacesDomain.CloudSettings {
    SpacesDomain.CloudSettings(
      endpoint: trim(endpoint),
      bucket: trim(bucket),
      region: trim(region),
      accessKeyID: trim(accessKeyID),
      locked: !passphrase.isEmpty
    )
  }

  var trimmedSecret: String { trim(secretKey) }

  /// The passphrase as typed (spaces in it count), or `nil` for none.
  var passphraseToSave: String? { passphrase.isEmpty ? nil : passphrase }

  private func trim(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

enum CloudCopy {
  static let intro =
    "Keep a copy of your library in cloud storage you own, so your other Macs can use it too. "
    + "This Mac keeps the main copy, and Spaces works the same offline."

  static let notConnectedTitle = "No storage connected"
  static let notConnectedDetail =
    "Works with Cloudflare R2, Amazon S3, Backblaze B2 and other storage that works like Amazon S3."

  static let lockedBadge = "Locked with your passphrase"
  static let notLockedBadge = "Not locked"

  static let disconnectDetail = "Stop copying. The bucket and this Mac's data stay as they are."
  static let disconnectTitle = "Disconnect cloud storage?"
  static func disconnectWarning(locked: Bool) -> String {
    "Spaces stops copying. The bucket and the data on this Mac stay as they are. To connect again, "
      + "you need the keys\(locked ? " and the passphrase" : "")."
  }

  static let dialogSubtitle = "Spaces checks the bucket first. The keys are saved on this Mac only."
  static let regionHint = "auto for Cloudflare R2"
  static let passphraseNote =
    "Locks every file before it leaves this Mac. Your other Macs need the same passphrase."
  static let passphraseWarning =
    "If you lose it, the copy in the cloud can't be read. Spaces can't get it back for you."

  struct Fact {
    var symbol: String
    var title: String
    var detail: String
  }

  static let facts: [Fact] = [
    Fact(
      symbol: "arrow.triangle.2.circlepath",
      title: "What is copied",
      detail: "Dictionary words, snippets, daily tasks and finished meetings."
    ),
    Fact(
      symbol: "laptopcomputer",
      title: "What stays on this Mac",
      detail: "Settings, keys, dictation history and audio."
    ),
    Fact(
      symbol: "externaldrive",
      title: "Your storage",
      detail:
        "You own the bucket. There is no Spaces company server, so your files go only to places you own."
    ),
    Fact(
      symbol: "lock",
      title: "Optional passphrase",
      detail: "Locks every file on this Mac before it is sent, so the storage company can't read it."
    ),
  ]

  /// The storage address's host, such as `abc.r2.cloudflarestorage.com`.
  static func host(of cloud: SpacesDomain.CloudSettings) -> String {
    (try? cloud.endpointHost()) ?? cloud.endpoint
  }

  /// The status row: a few words, then the detail.
  static func status(_ state: CloudSyncState, now: Date) -> (title: String, detail: String) {
    func copied(_ date: Date?) -> String? {
      date.map { "Last copied \(AgentStatus.ago($0, now: now))." }
    }
    switch state {
    case .off: return ("Not synced yet", "Spaces copies your library in a moment.")
    case .syncing(let last): return ("Syncing…", copied(last) ?? "Copying your library.")
    case .synced(let date): return ("Up to date", copied(date) ?? "")
    case .failed(let message, let last):
      return ("Could not sync", [message, copied(last)].compactMap(\.self).joined(separator: " "))
    }
  }
}

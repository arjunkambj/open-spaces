import SpacesDomain
import SpacesEngine
import SwiftUI

// MARK: - Section

/// Settings › Cloud, "Your own server": set up the user's own Spaces server on Cloudflare, or
/// see its address for AI tools and disconnect it. Shown while storage is connected.
struct CloudServerSettings: View {
  let cloud: SpacesDomain.CloudSettings
  @Binding var dialog: SettingsDialog?

  @Environment(AppModel.self) private var model

  var body: some View {
    PageSection("Your own server (optional)") {
      Card(padding: 0) {
        if let server = model.cloudServer {
          ServerConnectedRows(server: server, locked: cloud.locked, dialog: $dialog)
        } else {
          SettingRow(ServerCopy.notConnectedTitle, description: ServerCopy.pitch) {
            Button("Set up server") { dialog = .setUpServer }
              .buttonStyle(.spaces(.secondary, size: .small))
          }
        }
      }
    }
  }
}

/// The rows of a connected server: which one, the address for AI tools, and Disconnect.
private struct ServerConnectedRows: View {
  let server: URL
  let locked: Bool
  @Binding var dialog: SettingsDialog?

  @Environment(AppModel.self) private var model
  @State private var token: String?
  @State private var isLoaded = false

  var body: some View {
    VStack(alignment: .leading, spacing: Spaces.Space.xs) {
      HStack(spacing: Spaces.Space.s) {
        Text(server.host ?? server.absoluteString).spacesText(.bodyStrong)
        Badge("Connected", tone: .success)
      }
      Text(ServerCopy.connectedDetail(locked: locked))
        .spacesText(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .padding(.horizontal, SetupMetrics.rowInset)
    .padding(.vertical, Spaces.Space.l)
    SettingsDivider()
    SettingsItem("Remote access for AI tools", description: ServerCopy.remoteDetail, layout: .stacked) {
      VStack(alignment: .leading, spacing: Spaces.Space.s) {
        if let token {
          SecretAddressBlock(address: ServerCopy.mcpAddress(server: server, token: token))
          CloudNote(ServerCopy.addressWarning, symbol: "exclamationmark.triangle.fill", isStrong: true)
        } else if isLoaded {
          CloudNote(ServerCopy.missingToken, symbol: "exclamationmark.triangle.fill", isStrong: true)
        }
        if locked { CloudNote(ServerCopy.lockedNote, symbol: "lock.fill") }
      }
    }
    SettingsDivider()
    SettingRow("Disconnect server", description: ServerCopy.disconnectDetail) {
      Button("Disconnect…") { dialog = .disconnectServer }
        .buttonStyle(.spaces(.ghost, size: .small))
        .accessibilityLabel("Disconnect your server")
    }
    .task(id: server) {
      token = await model.serverToken()
      isLoaded = true
    }
  }
}

/// A line of caption text with a small symbol in front.
private struct CloudNote: View {
  let text: String
  let symbol: String
  var isStrong = false

  init(_ text: String, symbol: String, isStrong: Bool = false) {
    self.text = text
    self.symbol = symbol
    self.isStrong = isStrong
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Spaces.Space.s) {
      Image(systemName: symbol)
        .spacesText(.caption, color: isStrong ? Spaces.Color.warning : Spaces.Color.textSecondary)
        .accessibilityHidden(true)
      Text(text)
        .spacesText(isStrong ? .captionStrong : .caption)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}

/// An address with a password in it: hidden until Show is pressed, and a copy button.
private struct SecretAddressBlock: View {
  let address: ServerCopy.Address

  @State private var isRevealed = false
  @State private var copied = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Spaces.Radius.control, style: .continuous)
    HStack(alignment: .center, spacing: Spaces.Space.xs) {
      Text(isRevealed ? address.full : address.masked)
        .spacesText(.mono)
        .textSelection(.enabled)
        .lineLimit(isRevealed ? nil : 1)
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Spaces.Space.s)
        .accessibilityLabel("Address for AI tools")
        .accessibilityValue(isRevealed ? address.full : "Hidden")
      IconButton(isRevealed ? "eye.slash" : "eye", label: isRevealed ? "Hide address" : "Show address") {
        isRevealed.toggle()
      }
      IconButton(copied ? "checkmark" : "doc.on.doc", label: copied ? "Copied" : "Copy address") {
        ScreenClipboard.copy(address.full)
        copied = true
      }
    }
    .padding(.leading, Spaces.Space.m)
    .padding(.trailing, Spaces.Space.xs)
    .padding(.vertical, Spaces.Space.xs)
    .background(Spaces.Color.raised, in: shape)
    .overlay { shape.strokeBorder(Spaces.Color.borderStrong, lineWidth: Spaces.Stroke.hairline) }
    .task(id: copied) {
      guard copied else { return }
      try? await Task.sleep(for: .seconds(1.6))
      if !Task.isCancelled { copied = false }
    }
  }
}

// MARK: - Set-up dialog

/// The steps to put the user's own server on Cloudflare, then connect it. The password the
/// dialog offers is kept by the settings screen, so it stays the same while settings are open.
struct ServerSetupDialog: View {
  @Binding var token: String
  private let onClose: () -> Void

  @Environment(AppModel.self) private var model
  @State private var address: String
  @State private var error: String?
  @State private var isConnecting = false

  init(token: Binding<String>, preview: SettingsPreview = SettingsPreview(), onClose: @escaping () -> Void) {
    _token = token
    self.onClose = onClose
    _address = State(initialValue: preview.serverAddressDraft)
    _error = State(initialValue: preview.serverError)
  }

  var body: some View {
    let draft = CloudServerDraft(address: address, token: token)
    DialogCard(
      title: "Set up your own server",
      subtitle: ServerCopy.setupSubtitle,
      width: 560,
      onClose: onClose
    ) {
      if let error {
        Banner(.error, title: "Could not connect", message: error)
      }
      ViewThatFits(in: .vertical) {
        steps(draft)
        ScrollView { steps(draft) }
      }
    } footer: {
      SetupLink("Setup guide", url: SetupLinks.cloudGuide)
      Spacer()
      Button("Cancel", action: onClose).buttonStyle(.spaces())
      Button(isConnecting ? "Connecting…" : "Connect") { connect(draft) }
        .buttonStyle(.spaces(.primary))
        .keyboardShortcut(.defaultAction)
        .disabled(isConnecting || !draft.isComplete)
    }
    .onChange(of: address) { _, _ in error = nil }
    .onChange(of: token) { _, _ in error = nil }
  }

  private func steps(_ draft: CloudServerDraft) -> some View {
    VStack(alignment: .leading, spacing: Spaces.Space.xl) {
      SetupStep(1, title: "Copy this password") {
        HStack(alignment: .top, spacing: Spaces.Space.xs) {
          SpacesTextField(text: $token, placeholder: "Server password", error: draft.tokenError)
            .autocorrectionDisabled()
          IconButton("doc.on.doc", label: "Copy the password") { ScreenClipboard.copy(token) }
            .frame(minHeight: 38)
        }
        Text(ServerCopy.passwordNote)
          .spacesText(.caption)
          .fixedSize(horizontal: false, vertical: true)
      }
      SetupStep(2, title: "Put the server on Cloudflare") {
        SetupLink("Deploy to Cloudflare", url: SetupLinks.deployServer, style: .bodyStrong)
        Text(ServerCopy.bucketNote(model.settings.cloud?.bucket))
          .spacesText(.caption)
          .fixedSize(horizontal: false, vertical: true)
      }
      SetupStep(3, title: "Paste the server's address") {
        SpacesTextField(
          text: $address,
          placeholder: "https://spaces-cloud.example.workers.dev",
          error: draft.addressError
        )
        .autocorrectionDisabled()
        .onSubmit { connect(draft) }
        Text("Cloudflare shows it when the server is ready.").spacesText(.caption)
      }
    }
    .disabled(isConnecting)
  }

  private func connect(_ draft: CloudServerDraft) {
    guard !isConnecting, draft.isComplete else { return }
    isConnecting = true
    Task {
      do {
        try await model.connectServer(draft.trimmedAddress, token: draft.trimmedToken)
        onClose()
      } catch {
        self.error = error.localizedDescription
      }
      isConnecting = false
    }
  }
}

/// One numbered step of a set-up: the number, a title, and what to do.
private struct SetupStep<Content: View>: View {
  private let number: Int
  private let title: String
  private let content: Content

  init(_ number: Int, title: String, @ViewBuilder content: () -> Content) {
    self.number = number
    self.title = title
    self.content = content()
  }

  var body: some View {
    HStack(alignment: .top, spacing: Spaces.Space.m) {
      Text("\(number)")
        .spacesText(.captionStrong)
        .frame(width: Spaces.Space.xl, height: Spaces.Space.xl)
        .background(Spaces.Color.surfaceSelected, in: Circle())
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Spaces.Space.s) {
        Text(title)
          .spacesText(.bodyStrong)
          .accessibilityLabel("Step \(number): \(title)")
          .accessibilityAddTraits(.isHeader)
        content
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

// MARK: - Logic

/// What has been typed into the server dialog, and what is wrong with it. A field that is still
/// empty is not called wrong: the Connect button just stays off.
struct CloudServerDraft: Equatable, Sendable {
  var address: String
  var token: String

  /// The shortest password the server takes.
  static let tokenMinimum = 32

  var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
  var trimmedToken: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }

  var addressError: String? {
    guard !trimmedAddress.isEmpty else { return nil }
    do {
      _ = try SpacesDomain.CloudSettings.serverAddress(trimmedAddress)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  var tokenError: String? {
    trimmedToken.count < Self.tokenMinimum
      ? "The password must be at least \(Self.tokenMinimum) characters." : nil
  }

  var isComplete: Bool {
    !trimmedAddress.isEmpty && addressError == nil && tokenError == nil
  }
}

enum ServerCopy {
  static let notConnectedTitle = "No server connected"
  static let pitch =
    "Adds share links for meeting notes, and lets AI tools like Claude.ai read your meetings and "
    + "tasks while your Mac is off."
  static func connectedDetail(locked: Bool) -> String {
    locked ? "Share links work." : "Share links work, and AI tools can reach your library."
  }
  static let remoteDetail = "Paste this into Claude.ai, ChatGPT or another AI tool as a custom connector."
  static let addressWarning = "Anyone with this address can read your meetings. Treat it like a password."
  static let missingToken =
    "The server's password is not saved on this Mac. Disconnect the server and set it up again."
  static let lockedNote =
    "Your library is locked with your passphrase, so AI tools can't read it. Share links still work."
  static let disconnectDetail = "Pages you shared keep working until you stop sharing them."
  static let disconnectTitle = "Disconnect your server?"
  static let disconnectWarning =
    "This Mac stops using it. Pages you shared keep working until you stop sharing them. "
    + "The server stays on your Cloudflare account."

  static let setupSubtitle =
    "It runs on your own Cloudflare account and reads the same R2 bucket as this Mac. "
    + "Cloudflare's free plan covers share links and a small library."
  static let passwordNote =
    "Paste it as SPACES_TOKEN when Cloudflare asks, and keep a copy somewhere safe. "
    + "Set up the server already? Put its password here instead."

  /// - bucket: the name of the bucket this Mac uses, when one is connected.
  static func bucketNote(_ bucket: String?) -> String {
    guard let bucket else { return "For BUCKET, pick the bucket this Mac uses." }
    return "For BUCKET, pick \(bucket), the bucket this Mac uses."
  }

  /// The address AI tools use: the server's MCP address with the password at the end.
  struct Address: Equatable {
    var full: String
    var masked: String
  }

  static func mcpAddress(server: URL, token: String) -> Address {
    let base = server.appendingPathComponent("mcp").absoluteString + "/"
    return Address(full: base + token, masked: base + String(repeating: "•", count: 12))
  }
}

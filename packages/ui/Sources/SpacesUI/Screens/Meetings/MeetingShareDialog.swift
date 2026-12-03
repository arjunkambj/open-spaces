import SpacesDomain
import SpacesEngine
import SwiftUI

/// Shares a finished meeting's notes as a web page on the user's own server: makes the link,
/// shows it to copy, writes the page again, or takes it down. Without a server it says where to
/// connect one.
struct MeetingShareDialog: View {
  let meeting: Meeting
  let onClose: () -> Void

  @Environment(AppModel.self) private var model
  @State private var working: Work?
  @State private var error: String?

  private enum Work {
    case sharing, updating, stopping
  }

  var body: some View {
    let link = model.shareLink(for: meeting)
    if model.cloudServer == nil {
      DialogCard(title: "Share the notes", subtitle: ShareCopy.noServer, width: 440, onClose: onClose) {
        EmptyView()
      } footer: {
        Button("OK", action: onClose).buttonStyle(.spaces(.primary)).keyboardShortcut(.defaultAction)
      }
    } else if let link, let shared = meeting.share {
      DialogCard(title: "Shared", subtitle: ShareCopy.sharedSubtitle, width: 480, onClose: onClose) {
        errorBanner
        CopyBlock("Share link", text: link.absoluteString)
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
          Text(ShareCopy.updated(shared.sharedAt, now: timeline.date))
            .spacesText(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
      } footer: {
        Button(working == .stopping ? "Stopping…" : "Stop sharing") { run(.stopping) }
          .buttonStyle(.spaces(.ghost))
          .disabled(working != nil)
        Spacer()
        Button(working == .updating ? "Updating…" : "Update page") { run(.updating) }
          .buttonStyle(.spaces())
          .disabled(working != nil)
        Button("Done", action: onClose)
          .buttonStyle(.spaces(.primary))
          .keyboardShortcut(.defaultAction)
      }
    } else {
      DialogCard(title: "Share the notes", subtitle: ShareCopy.newSubtitle, width: 440, onClose: onClose) {
        errorBanner
        Text(ShareCopy.what)
          .spacesText(.body, color: Spaces.Color.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
      } footer: {
        Button("Cancel", action: onClose).buttonStyle(.spaces())
        Button(working == .sharing ? "Sharing…" : "Make a link") { run(.sharing) }
          .buttonStyle(.spaces(.primary))
          .keyboardShortcut(.defaultAction)
          .disabled(working != nil)
      }
    }
  }

  @ViewBuilder private var errorBanner: some View {
    if let error {
      Banner(.error, title: "Could not share", message: error)
    }
  }

  private func run(_ work: Work) {
    guard working == nil else { return }
    working = work
    error = nil
    let id = meeting.id
    Task {
      do {
        switch work {
        case .sharing, .updating: try await model.shareMeeting(id)
        case .stopping: try await model.stopSharingMeeting(id)
        }
      } catch {
        self.error = error.localizedDescription
      }
      working = nil
    }
  }
}

enum ShareCopy {
  static let noServer = "Connect your own server in Settings → Cloud to share notes."
  static let newSubtitle = "Anyone with the link can read the notes on a web page."
  static let what = "Shares the title, date, AI notes and your notes. Never the transcript or audio."
  static let sharedSubtitle = "Anyone with the link can read the notes. Stop sharing to take the page down."

  /// When the page was written, and that later edits need an update.
  static func updated(_ date: Date, now: Date) -> String {
    "Page written \(AgentStatus.ago(date, now: now)). Changes you make later show up after you "
      + "update the page."
  }

  /// The toolbar button's name.
  static func button(isShared: Bool) -> String {
    isShared ? "Shared" : "Share"
  }
}

import SpacesDomain
import SpacesEngine
import SwiftUI

/// A small floating capsule for a corner of the window while a meeting is being recorded:
/// a red dot, the meeting's title, a running clock and Stop. Clicking it, Stop aside, opens
/// the meeting. Shows nothing while no meeting is being recorded.
///
/// Reads `AppModel` from the environment.
public struct MeetingLiveControl: View {
  private let onOpen: (Meeting.ID) -> Void

  @Environment(AppModel.self) private var model

  /// - onOpen: opens the meeting being recorded, given its ID.
  public init(onOpen: @escaping (Meeting.ID) -> Void) {
    self.onOpen = onOpen
  }

  public var body: some View {
    if let live = model.meetings.live {
      // The stored title, so a rename made while recording shows here too.
      let title = model.meetingList.first { $0.id == live.meetingID }?.title ?? live.title
      LiveCapsule(title: title, startedAt: live.startedAt) {
        onOpen(live.meetingID)
      } onStop: {
        Task { await model.meetings.stop() }
      }
      // A new recording starts with a fresh Stop button.
      .id(live.meetingID)
    }
  }
}

/// Sizes of the capsule that are not gaps.
private enum LiveControlMetrics {
  /// The widest the title gets before it is cut short.
  static let titleWidth: CGFloat = 160
  /// The round Stop button.
  static let stopButton: CGFloat = 28
  /// The soft shadow under the capsule, the same as a toast's.
  static let shadowOpacity = 0.14
  static let shadowRadius: CGFloat = 16
  static let shadowDrop: CGFloat = 6
  /// How strong the clock is next to the title, until the pointer is over it.
  static let clockOpacity = 0.72
  /// The light disc behind the Stop symbol.
  static let stopFillOpacity = 0.16
  /// The Stop button once pressed, while the recording ends.
  static let stoppingOpacity = 0.5
}

/// The capsule itself: dark in light mode and light in dark mode, like a toast, so it stands
/// out from whatever page is under it.
private struct LiveCapsule: View {
  let title: String
  let startedAt: Date
  let onOpen: () -> Void
  let onStop: () -> Void

  @Environment(\.colorScheme) private var scheme
  @State private var isStopping = false
  @State private var isHovered = false

  var body: some View {
    TimelineView(.periodic(from: startedAt, by: 1)) { timeline in
      let clock = MeetingsLogic.clock(timeline.date.timeIntervalSince(startedAt))
      HStack(spacing: Spaces.Space.xs) {
        openButton(clock: clock)
        stopButton
      }
    }
    .padding(Spaces.Space.xs)
    .background {
      Capsule()
        .fill(Spaces.Color.inverse)
        .shadow(
          color: .black.opacity(LiveControlMetrics.shadowOpacity),
          radius: LiveControlMetrics.shadowRadius,
          y: LiveControlMetrics.shadowDrop
        )
    }
    .fixedSize()
  }

  private func openButton(clock: String) -> some View {
    Button(action: onOpen) {
      HStack(spacing: Spaces.Space.s) {
        Circle()
          .fill(Spaces.Color.recording)
          // The capsule is dark in light mode and light in dark mode, so the red flips too.
          .environment(\.colorScheme, scheme == .dark ? .light : .dark)
          .frame(width: MeetingsMetrics.recordingDot, height: MeetingsMetrics.recordingDot)
        Text(title)
          .spacesText(.captionStrong, color: Spaces.Color.onInverse)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: LiveControlMetrics.titleWidth, alignment: .leading)
        Text(clock)
          .monospacedDigit()
          .spacesText(
            .caption,
            color: Spaces.Color.onInverse.opacity(isHovered ? 1 : LiveControlMetrics.clockOpacity)
          )
      }
      .padding(.leading, Spaces.Space.m)
      .padding(.trailing, Spaces.Space.xs)
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .animation(Spaces.Motion.quick, value: isHovered)
    .help("Open the meeting")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Recording: \(title)")
    .accessibilityValue(clock)
    .accessibilityHint("Opens the meeting")
    .accessibilityAddTraits(.isButton)
  }

  private var stopButton: some View {
    Button {
      isStopping = true
      onStop()
    } label: {
      Image(systemName: "stop.fill")
        .spacesText(.captionStrong, color: Spaces.Color.onInverse)
        .frame(width: LiveControlMetrics.stopButton, height: LiveControlMetrics.stopButton)
        .background(Circle().fill(Spaces.Color.onInverse.opacity(LiveControlMetrics.stopFillOpacity)))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .disabled(isStopping)
    .opacity(isStopping ? LiveControlMetrics.stoppingOpacity : 1)
    .help("Stop recording")
    .accessibilityLabel("Stop recording")
  }
}

import SpacesEngine
import SwiftUI

/// Snapshot cases for the floating control of a live recording. See `SnapshotCase`.
enum MeetingLiveControlSnapshots {
  @MainActor static var cases: [SnapshotCase] {
    [
      // Over another page, in the corner where the Mac app puts it.
      SnapshotCase("meeting-live-control", model: { recording("Pricing review") }) {
        HomeScreen(showAgents: {})
          .overlay(alignment: .bottomTrailing) {
            MeetingLiveControl { _ in }.padding(Spaces.Space.xl)
          }
      },
      SnapshotCase(
        "meeting-live-control-long-title",
        canvas: .custom(width: 420, height: 120),
        model: { recording("Quarterly planning with the design and research teams") }
      ) {
        MeetingLiveControl { _ in }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Spaces.Color.panel)
      },
    ]
  }

  /// The demo model with a meeting being recorded.
  @MainActor
  private static func recording(_ title: String) -> AppModel {
    let model = AppModel.demo()
    Task { _ = try? await model.meetings.start(title: title) }
    return model
  }
}

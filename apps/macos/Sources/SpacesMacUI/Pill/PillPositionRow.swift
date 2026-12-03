import SpacesUI
import SwiftUI

/// The row of Settings that says where the floating pill sits: a small picture of a screen
/// with the pill's eight spots to click, and a button that puts it back at the bottom middle.
/// The hub hands it to the settings screen, which shows it under "Show the floating pill".
struct PillPositionRow: View {
  @Environment(MacControls.self) private var controls

  var body: some View {
    let spots = controls.pillSpots
    SettingRow("Pill position", description: Self.description) {
      VStack(alignment: .trailing, spacing: Spaces.Space.s) {
        // A pill dragged off the eight spots lights none of them: lighting the nearest one
        // would show it somewhere it is not.
        PillScreenPicture(chosen: PillPosition(spots.spot)) { spots.move(to: $0.spot) }
        Button("Reset to bottom middle") { spots.reset() }
          .buttonStyle(.spaces(.secondary, size: .small))
          .disabled(!spots.isMoved)
      }
    }
  }

  private static let description =
    "Click a spot, or drag the pill itself to any edge. At the left or right it stands upright."
}

/// Sizes of the little screen, in points. Nothing in the kit is this small.
private enum PictureMetrics {
  static let screen = CGSize(width: 176, height: 110)
  static let menuBar: CGFloat = 7
  static let dock = CGSize(width: 64, height: 5)
  /// From the bottom of the screen to the bottom of the Dock.
  static let dockGap: CGFloat = 3
  /// A spot lying flat (top and bottom). Upright spots turn it on its side.
  static let spot = CGSize(width: 22, height: 7)
  /// The area around a spot that takes the click.
  static let target = CGSize(width: 30, height: 18)
  /// From the edge of the part of the screen the pill may use to a spot.
  static let inset: CGFloat = 5
  static let dash: [CGFloat] = [2, 2]

  /// The part of the little screen the pill may use: under the menu bar, above the Dock.
  static var usable: CGRect {
    let bottom = screen.height - dockGap - dock.height
    return CGRect(x: 0, y: menuBar, width: screen.width, height: bottom - menuBar)
  }

  /// The middle of a spot in the picture, measured from its top left. Placed by the same
  /// numbers as the real pill, so the picture matches the screen.
  static func center(of spot: PillSpot) -> CGPoint {
    let area = usable
    let along = CGFloat(spot.along)
    let inward = inset + Self.spot.height / 2
    switch spot.edge {
    case .bottom: return CGPoint(x: lane(along, area.minX, area.width), y: area.maxY - inward)
    case .top: return CGPoint(x: lane(along, area.minX, area.width), y: area.minY + inward)
    // Along a side edge, 0 is the bottom: the picture measures from the top.
    case .left: return CGPoint(x: area.minX + inward, y: lane(1 - along, area.minY, area.height))
    case .right: return CGPoint(x: area.maxX - inward, y: lane(1 - along, area.minY, area.height))
    }
  }

  /// A point `along` a stretch, kept far enough from its ends for a whole spot.
  private static func lane(_ along: CGFloat, _ start: CGFloat, _ length: CGFloat) -> CGFloat {
    let room = inset + spot.width / 2
    return min(max(start + along * length, start + room), start + length - room)
  }
}

/// A small screen with a menu bar and a Dock, and the pill's eight spots on it. Each spot is
/// a button; the one the pill is at is filled in.
private struct PillScreenPicture: View {
  let chosen: PillPosition?
  let pick: @MainActor (PillPosition) -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Spaces.Radius.small, style: .continuous)
    ZStack {
      ForEach(PillPosition.allCases, id: \.self) { position in
        SpotButton(position: position, isChosen: position == chosen) { pick(position) }
          .position(PictureMetrics.center(of: position.spot))
      }
    }
    .frame(width: PictureMetrics.screen.width, height: PictureMetrics.screen.height)
    .background {
      ZStack(alignment: .top) {
        shape.fill(Spaces.Color.raised)
        UnevenRoundedRectangle(
          topLeadingRadius: Spaces.Radius.small,
          topTrailingRadius: Spaces.Radius.small,
          style: .continuous
        )
        .fill(Spaces.Color.surfaceSelected)
        .frame(height: PictureMetrics.menuBar)
      }
      .overlay(alignment: .bottom) {
        Capsule()
          .fill(Spaces.Color.surfaceSelected)
          .frame(width: PictureMetrics.dock.width, height: PictureMetrics.dock.height)
          .padding(.bottom, PictureMetrics.dockGap)
      }
    }
    .overlay { shape.strokeBorder(Spaces.Color.borderStrong, lineWidth: Spaces.Stroke.hairline) }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Pill position on the screen")
  }
}

/// One spot on the little screen: a capsule lying flat at the top and bottom, upright at the sides.
private struct SpotButton: View {
  let position: PillPosition
  let isChosen: Bool
  let action: @MainActor () -> Void
  @State private var isHovered = false

  var body: some View {
    let upright = position.spot.edge.isSide
    let spot = PictureMetrics.spot
    let target = PictureMetrics.target
    Button(action: action) {
      capsule
        .frame(width: upright ? spot.height : spot.width, height: upright ? spot.width : spot.height)
        .frame(width: upright ? target.height : target.width, height: upright ? target.width : target.height)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .animation(Spaces.Motion.quick, value: isHovered)
    .animation(Spaces.Motion.quick, value: isChosen)
    .help(position.title)
    .accessibilityLabel("Move the pill to \(position.title.lowercased())")
    .accessibilityAddTraits(isChosen ? .isSelected : [])
  }

  @ViewBuilder private var capsule: some View {
    if isChosen {
      Capsule().fill(Spaces.Color.textPrimary)
    } else if isHovered {
      Capsule()
        .fill(Spaces.Color.surfaceHover)
        .overlay { Capsule().strokeBorder(Spaces.Color.textSecondary, lineWidth: Spaces.Stroke.hairline) }
    } else {
      Capsule()
        .strokeBorder(
          Spaces.Color.textTertiary,
          style: StrokeStyle(lineWidth: Spaces.Stroke.hairline, dash: PictureMetrics.dash)
        )
    }
  }
}

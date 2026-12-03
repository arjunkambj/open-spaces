import SpacesDomain
import SpacesEngine
import SpacesMac
import SpacesUI
import SwiftUI

/// The content of the main window: first-run setup until it is done, then the
/// sidebar and the selected screen side by side, with Settings as a card on top.
///
/// Reads `AppModel` and `MacControls` from the environment. Give it a window
/// whose content runs under a transparent title bar.
public struct HubView: View {
  @Environment(AppModel.self) private var model
  @Environment(MacControls.self) private var controls
  @Bindable private var navigation: HubNavigation

  public init(navigation: HubNavigation) {
    self.navigation = navigation
  }

  public var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Spaces.Color.window.ignoresSafeArea())
  }

  @ViewBuilder private var content: some View {
    if !model.isLoaded {
      SwiftUI.Color.clear
    } else if !model.settings.isOnboarded {
      OnboardingFlow(practice: AnyView(PracticeStep()))
    } else {
      hub
    }
  }

  private var hub: some View {
    GeometryReader { proxy in
      // The window's title bar is see-through and sits over the top of this view.
      let strip = max(proxy.safeAreaInsets.top, HubMetrics.minimumStrip)
      // Two flat columns that run the full height of the window, a hairline between them.
      HStack(spacing: 0) {
        if !navigation.sidebarHidden {
          HStack(spacing: 0) {
            Sidebar(navigation: navigation)
              .padding(.top, strip)
              .frame(width: HubMetrics.sidebarWidth)
            Rectangle()
              .fill(Spaces.Color.border)
              .frame(width: Spaces.Stroke.hairline)
              .accessibilityHidden(true)
          }
          .transition(.move(edge: .leading).combined(with: .opacity))
        }
        panel
          .padding(.top, strip)
          .background(Spaces.Color.panel)
      }
      .overlay(alignment: .top) {
        TitleStrip(navigation: navigation)
          .frame(height: strip)
      }
      .ignoresSafeArea(edges: .top)
      .animation(Spaces.Motion.smooth, value: navigation.sidebarHidden)
    }
    .modal(isPresented: $navigation.showsSettings) {
      SettingsScreen(
        shortcuts: AnyView(ShortcutsEditor()),
        onClose: { navigation.showsSettings = false },
        appearance: AnyView(AppearanceRow(navigation: navigation)),
        pill: AnyView(PillPositionRow()),
        section: navigation.settingsSection
      )
      .frame(maxWidth: HubMetrics.settingsSize.width, maxHeight: HubMetrics.settingsSize.height)
      .modalSurface()
    }
  }

  private var panel: some View {
    VStack(spacing: 0) {
      notices
      screen
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Below the screen, not over it, so it never covers a control in that corner.
        .safeAreaInset(edge: .bottom, spacing: 0) {
          ZStack(alignment: .trailing) {
            if showsLiveControl {
              MeetingLiveControl { navigation.show(meeting: $0) }
                .padding(.horizontal, Spaces.Space.xl)
                .padding(.vertical, Spaces.Space.m)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
          .animation(Spaces.Motion.spring, value: showsLiveControl)
        }
    }
  }

  /// Whether the floating control of the meeting being recorded shows. Not on the Meetings
  /// list, which has its own card for it, nor on that meeting's own page.
  private var showsLiveControl: Bool {
    guard let live = model.meetings.live else { return false }
    let onMeetings = navigation.section == .meetings
    return !(onMeetings && (navigation.meeting == nil || navigation.meeting == live.meetingID))
  }

  @ViewBuilder private var screen: some View {
    switch navigation.section {
    case .home: HomeScreen(showAgents: { navigation.showSettings(.agents) })
    case .tasks: TasksScreen(openMeeting: { navigation.show(meeting: $0) })
    case .meetings: MeetingsScreen(selection: $navigation.meeting)
    case .dictionary: DictionaryScreen()
    case .snippets: SnippetsScreen()
    case .style: StyleScreen()
    }
  }

  /// Things the person should know whatever screen is open.
  @ViewBuilder private var notices: some View {
    let showsShortcutNotice = controls.needsAccessibility
    let error = model.errorMessage
    // The Meetings screen says this itself.
    let meetingProblem = navigation.section == .meetings ? nil : model.meetings.lastError
    if showsShortcutNotice || error != nil || meetingProblem != nil {
      VStack(spacing: Spaces.Space.s) {
        if showsShortcutNotice {
          Banner(
            .warning,
            title: "Your shortcuts are off",
            message:
              "Spaces needs Accessibility access to notice your shortcut keys and to type for you."
          ) {
            Button("Turn on") { controls.requestPermission(.accessibility) }
              .buttonStyle(.spaces(.tertiary, size: .small))
          }
        }
        if let error {
          Banner(.error, title: error) {
            IconButton("xmark", label: "Dismiss", size: .small) { model.errorMessage = nil }
          }
        }
        if let meetingProblem {
          Banner(.warning, title: meetingProblem) {
            IconButton("xmark", label: "Dismiss", size: .small) { model.meetings.lastError = nil }
          }
        }
      }
      .padding([.horizontal, .top], Spaces.Space.l)
      .transition(.opacity)
    }
  }
}

enum HubMetrics {
  static let sidebarWidth: CGFloat = 200
  static let settingsSize = CGSize(width: 960, height: 640)
  /// The height of the top strip when the window has no title bar to match (snapshots).
  static let minimumStrip: CGFloat = 32
  /// Room for the close, minimise and zoom buttons at the left of the strip.
  static let windowButtons: CGFloat = 76
}

/// The strip across the top of the hub, level with the window buttons: only the sidebar
/// switch. The rest of it is empty, so the window can be dragged by it.
struct TitleStrip: View {
  @Bindable var navigation: HubNavigation

  var body: some View {
    HStack(spacing: Spaces.Space.s) {
      IconButton(
        "sidebar.left",
        label: navigation.sidebarHidden ? "Show the sidebar" : "Hide the sidebar",
        size: .small
      ) {
        navigation.sidebarHidden.toggle()
      }
      .padding(.leading, navigation.isFullScreen ? Spaces.Space.m : HubMetrics.windowButtons)
      Spacer()
    }
    .frame(maxHeight: .infinity)
  }
}

/// The left column of the hub: the name, the sections, and Settings at the foot.
struct Sidebar: View {
  @Environment(AppModel.self) private var model
  @Bindable var navigation: HubNavigation

  var body: some View {
    VStack(alignment: .leading, spacing: Spaces.Space.xxs) {
      Wordmark(size: 17)
        .padding(.horizontal, Spaces.Space.s)
        .padding(.top, Spaces.Space.s)
        .padding(.bottom, Spaces.Space.l)
      ForEach(HubNavigation.Section.allCases) { section in
        NavItem(
          section.title,
          systemImage: section.symbol,
          isSelected: navigation.section == section,
          badge: badge(for: section)
        ) {
          navigation.show(section)
        }
      }
      Spacer(minLength: Spaces.Space.l)
      NavItem("Settings", systemImage: "gearshape", isSelected: false) { navigation.showsSettings = true }
    }
    .padding(.horizontal, Spaces.Space.s)
    .padding(.bottom, Spaces.Space.s)
  }

  /// "Live" while a meeting is recorded; the number of tasks waiting for an OK.
  private func badge(for section: HubNavigation.Section) -> String? {
    switch section {
    case .meetings: return model.meetings.isRecording ? "Live" : nil
    case .tasks:
      let waiting = model.taskList.staged.count
      return waiting > 0 ? "\(waiting)" : nil
    default: return nil
    }
  }
}

/// The row of Settings that puts the floating pill back where it started. The hub hands it to
/// the settings screen, which shows it under "Show the floating pill".
struct PillPositionRow: View {
  @Environment(MacControls.self) private var controls

  var body: some View {
    SettingRow(
      "Pill position",
      description: "Drag the pill to any edge of the screen. At the left or right it stands upright."
    ) {
      Button("Reset pill position") { controls.pillSpots.reset() }
        .buttonStyle(.spaces(.secondary, size: .small))
        .disabled(!controls.pillSpots.isMoved)
    }
  }
}

/// The row of Settings that chooses light, dark or the Mac's own look. The hub hands it to the
/// settings screen, which shows it under "App".
struct AppearanceRow: View {
  @Bindable var navigation: HubNavigation

  var body: some View {
    SettingRow("Appearance") {
      Dropdown(
        "Appearance",
        selection: $navigation.theme,
        options: HubNavigation.Theme.allCases,
        title: \.title
      )
    }
  }
}

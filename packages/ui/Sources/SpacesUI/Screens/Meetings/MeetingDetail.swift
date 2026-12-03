import SpacesDomain
import SpacesEngine
import SwiftUI
import UniformTypeIdentifiers

/// One meeting: its title, tags and status, then its notes and the user's own notes, with the
/// transcript in a panel at the side. Also the page of the meeting being recorded, which opens
/// on the user's own notes and shows the recording in a strip along the bottom.
struct MeetingDetail: View {
  let id: Meeting.ID
  let questions: MeetingQuestions
  private let preset: MeetingsPreset
  /// Goes back to the list.
  private let onClose: () -> Void

  @Environment(AppModel.self) private var model

  @State private var tab: MeetingTab
  /// Set once a tab is chosen, by the preset or on opening, so a later change of phase
  /// does not pick it again.
  @State private var hasPickedTab: Bool
  @State private var showsTranscript: Bool
  /// Set while notes are being written that this page saw start, so it can show them when
  /// they are ready.
  @State private var awaitsNotes = false
  /// The notes there were when writing started, so a failed rewrite that leaves them is not
  /// taken for new ones.
  @State private var notesBefore: MeetingNotes?
  /// New notes were written while the user was on this page and has not looked at them yet.
  @State private var notesAreReady = false
  @State private var deleting: Meeting?
  @State private var deletingItem: ActionItem?
  @State private var isConfirmingRewrite = false
  /// The speaker whose new name is being typed.
  @State private var renamingSpeaker: Speaker?
  @State private var newSpeakerName = ""
  @State private var isExporting = false
  /// The dialog that shares the notes as a web page is open.
  @State private var isSharingLink = false
  @State private var isStopping = false
  @State private var toast: Toast?
  /// Set once the meeting has been seen, so a meeting that then goes away was deleted.
  @State private var wasFound = false

  init(
    id: Meeting.ID,
    questions: MeetingQuestions,
    preset: MeetingsPreset = MeetingsPreset(),
    onClose: @escaping () -> Void
  ) {
    self.id = id
    self.questions = questions
    self.preset = preset
    self.onClose = onClose
    _tab = State(initialValue: preset.tab ?? .notes)
    _hasPickedTab = State(initialValue: preset.tab != nil)
    _showsTranscript = State(initialValue: preset.showsTranscript)
  }

  var body: some View {
    let meeting = current
    ScrollViewReader { proxy in
      Group {
        if let meeting {
          found(meeting, proxy: proxy)
        } else if model.isLoaded {
          Page(title: "Meeting") {
            EmptyState("This meeting is not here", message: "It may have been deleted.") {
              SymbolTile("questionmark.folder")
            } action: {
              Button("Back to meetings", action: onClose)
                .buttonStyle(.spaces(.tertiary))
            }
          }
          .onBack(onClose)
        } else {
          Page(title: "Meeting") { MeetingsLoading() }.onBack(onClose)
        }
      }
    }
    .onChange(of: meeting != nil, initial: true) { _, isThere in
      if isThere {
        wasFound = true
      } else if wasFound {
        // Deleted here, by an agent or on another screen.
        onClose()
      }
    }
    .dialog(isPresented: isRenamingSpeaker, title: speakerDialogTitle, subtitle: speakerDialogSubtitle) {
      SpacesTextField(text: $newSpeakerName, placeholder: "Name", focusOnAppear: true)
        .onSubmit(renameSpeaker)
    } footer: {
      Button("Cancel") { renamingSpeaker = nil }
        .buttonStyle(.spaces())
      Button("Save", action: renameSpeaker)
        .buttonStyle(.spaces(.primary))
        .keyboardShortcut(.defaultAction)
        .disabled(Meeting.speakerName(newSpeakerName) == nil)
    }
  }

  // MARK: The meeting

  /// The stored meeting, with the newest transcript while it is being recorded. Right after
  /// a recording starts the list may not hold the meeting yet; the engine's copy stands in.
  private var current: Meeting? {
    let live = model.meetings.live.flatMap { $0.meetingID == id ? $0 : nil }
    if var stored = model.meetingList.first(where: { $0.id == id }) {
      if let live { stored.segments = live.segments }
      return stored
    }
    guard let live else { return nil }
    return Meeting(
      id: id,
      title: live.title,
      startedAt: live.startedAt,
      status: .recording,
      segments: live.segments
    )
  }

  private func found(_ meeting: Meeting, proxy: ScrollViewProxy) -> some View {
    let phase = MeetingsLogic.phase(
      of: meeting,
      liveID: model.meetings.live?.meetingID,
      processing: model.meetings.processing
    )
    let thread = questions.thread(for: id)
    let canAsk = phase != .live && phase != .processing && hasSomethingToAskAbout(meeting)
    // While the transcript is being written, the engine would write over a new name.
    let canRename = phase != .live && phase != .processing
    let onRenameSpeaker: ((Speaker) -> Void)? = canRename ? { startRenaming($0) } : nil

    return HStack(spacing: 0) {
      VStack(spacing: 0) {
        Page(title: "") {
          toolbar(meeting, phase: phase)
        } content: {
          header(meeting, phase: phase)
          if let problem = MeetingsLogic.problem(of: meeting, phase: phase) {
            Banner(problem.isSevere ? .error : .warning, title: problem.title, message: problem.message) {
              if let remedy = problem.remedy {
                Button(problem.actionTitle) { MeetingActions.fix(remedy, id, in: model) }
                  .buttonStyle(.spaces(.tertiary, size: .small))
              }
            }
          }
          Tabs(selection: $tab, options: MeetingTab.allCases) {
            $0.title
          }
          switch tab {
          case .notes:
            MeetingNotesTab(
              meeting: meeting,
              phase: phase,
              thread: thread,
              edit: edit,
              onDeleteItem: { deletingItem = $0 },
              onAskAgain: { entry in
                Task { await questions.askAgain(entry, about: id, with: model.meetings) }
              }
            )
          case .myNotes:
            if phase == .processing {
              MeetingProgressNote(
                title: "Writing your notes…",
                message: "Spaces is writing them from the transcript and what you typed here."
              )
            } else if notesAreReady {
              Banner(.success, title: "Your notes are ready") {
                Button("Show notes") { withAnimation(Spaces.Motion.smooth) { tab = .notes } }
                  .buttonStyle(.spaces(.tertiary, size: .small))
              }
            }
            MeetingMyNotesTab(meeting: meeting, isLive: phase == .live)
          }
        }
        .onBack(onClose)
        if phase == .live {
          MeetingLiveBar(
            startedAt: meeting.startedAt,
            lastWords: meeting.segments.last?.text,
            showsTranscript: showsTranscript,
            isStopping: isStopping,
            onToggleTranscript: toggleTranscript
          ) {
            isStopping = true
            Task { await model.meetings.stop() }
          }
        } else if tab == .notes, canAsk {
          MeetingAskBar(showsSuggestions: thread.isEmpty, isWaiting: questions.isWaiting(for: id)) {
            question in
            Task { await questions.ask(question, about: id, with: model.meetings) }
          }
        }
      }
      if showsTranscript {
        MeetingTranscriptPanel(
          segments: meeting.segments,
          phase: phase,
          initialFind: preset.find,
          onRename: onRenameSpeaker,
          onCopy: { copyTranscript(meeting) },
          onClose: toggleTranscript
        )
        .frame(width: MeetingsMetrics.transcriptPanel)
        .overlay(alignment: .leading) {
          Rectangle()
            .fill(Spaces.Color.border)
            .frame(width: Spaces.Stroke.hairline)
            .accessibilityHidden(true)
        }
        .transition(.move(edge: .trailing).combined(with: .opacity))
      }
    }
    .toast($toast)
    .modal(isPresented: $isSharingLink) {
      MeetingShareDialog(meeting: meeting) { isSharingLink = false }
    }
    .meetingDeleteDialog($deleting) { doomed in
      MeetingActions.delete(doomed.id, in: model)
      onClose()
    }
    .meetingConfirmDialog(
      isPresented: Binding(get: { deletingItem != nil }, set: { if !$0 { deletingItem = nil } }),
      title: "Delete this action item?",
      message: "“\(deletingItem?.text ?? "")” is removed from this meeting's notes.",
      confirm: "Delete"
    ) {
      if let item = deletingItem?.id {
        edit { $0.notes?.actionItems.removeAll { $0.id == item } }
      }
    }
    .meetingConfirmDialog(
      isPresented: $isConfirmingRewrite,
      title: "Write the notes again?",
      message: "The summary, key points, decisions and action items are written again from the "
        + "transcript and replace the ones here. Your own notes stay as they are.",
      confirm: "Write again",
      isDestructive: false
    ) {
      MeetingActions.writeNotes(id, in: model)
    }
    .fileExporter(
      isPresented: $isExporting,
      // Written only while the save panel is open.
      document: MeetingMarkdownFile(text: isExporting ? meeting.markdown() : ""),
      contentType: MeetingMarkdownFile.type,
      defaultFilename: MeetingsLogic.fileName(for: meeting)
    ) { result in
      if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
    }
    .onChange(of: phase, initial: true) { _, phase in
      // Notes that start being written here are announced when they are ready, never by moving
      // away from the user's own notes while they type. A failure ends the wait.
      if phase == .processing {
        notesBefore = meeting.notes
        awaitsNotes = true
        notesAreReady = false
      } else if phase != .ready {
        awaitsNotes = false
      }
    }
    .onChange(of: phase == .ready && meeting.notes != nil && meeting.notes != notesBefore) { _, isWritten in
      guard isWritten, awaitsNotes else { return }
      awaitsNotes = false
      notesAreReady = true
    }
    .onChange(of: tab) { _, tab in
      if tab == .notes { notesAreReady = false }
    }
    .onChange(of: thread) { _, thread in
      guard let last = thread.last else { return }
      withAnimation(Spaces.Motion.smooth) { proxy.scrollTo(last.id, anchor: .bottom) }
    }
    .onAppear {
      // A meeting being recorded opens on the user's own notes, to type in during the call.
      if !hasPickedTab, phase == .live { tab = .myNotes }
      hasPickedTab = true
      if preset.confirmsDelete { deleting = meeting }
      if let speaker = preset.renamesSpeaker { startRenaming(speaker) }
      if preset.sharesLink { isSharingLink = true }
    }
  }

  private func toggleTranscript() {
    withAnimation(Spaces.Motion.smooth) { showsTranscript.toggle() }
  }

  private func hasSomethingToAskAbout(_ meeting: Meeting) -> Bool {
    !meeting.segments.isEmpty || meeting.notes != nil || !meeting.userNotes.isEmpty
  }

  /// Changes the stored meeting, never a copy this screen holds: the engine or an agent
  /// may be writing to the same meeting.
  private func edit(_ change: @escaping @Sendable (inout Meeting) -> Void) {
    let id = id
    model.run { _ = try await $0.library.updateMeeting(id, change) }
  }

  private var isRenamingSpeaker: Binding<Bool> {
    Binding(get: { renamingSpeaker != nil }, set: { if !$0 { renamingSpeaker = nil } })
  }

  private var speakerDialogTitle: String { "Rename “\(renamingSpeaker?.label ?? "")”" }

  private let speakerDialogSubtitle =
    "Every line they said in this meeting, and every task they own, gets the new name."

  private func startRenaming(_ speaker: Speaker) {
    // A voice that has no name yet starts empty; a name starts as it is, to be corrected.
    newSpeakerName = speaker == .others || speaker.unnamedNumber != nil ? "" : speaker.label
    renamingSpeaker = speaker
  }

  private func renameSpeaker() {
    // Return in the field can reach this twice: from the field and from the default button.
    guard let speaker = renamingSpeaker, let name = Meeting.speakerName(newSpeakerName) else { return }
    renamingSpeaker = nil
    edit { $0.renameSpeaker(speaker, to: name) }
  }

  // MARK: Header

  @ViewBuilder
  private func toolbar(_ meeting: Meeting, phase: MeetingPhase) -> some View {
    // While recording, the strip at the bottom has the transcript and Stop buttons.
    if phase != .live {
      IconButton("text.quote", label: showsTranscript ? "Hide transcript" : "Show transcript") {
        toggleTranscript()
      }
      IconButton("doc.on.doc", label: "Copy the notes and transcript") { copyMarkdown(meeting) }
      // Sends the notes and transcript as text, to an app or a person. A web page is "Share" below.
      ShareLink(item: MeetingMarkdownShare(meeting: meeting), preview: SharePreview(meeting.title)) {
        Image(systemName: "square.and.arrow.up")
      }
      .buttonStyle(IconButtonStyle())
      .help("Send a copy")
      .accessibilityLabel("Send a copy")
      if phase == .ready {
        Button {
          isSharingLink = true
        } label: {
          Label(ShareCopy.button(isShared: meeting.share != nil), systemImage: "link")
        }
        .buttonStyle(.spaces(.secondary, size: .small))
        .help("Share the notes as a web page")
        .accessibilityLabel(meeting.share != nil ? "Shared. Show the link" : "Share the notes as a web page")
      }
    }
    OverflowMenu {
      if phase != .live {
        Button("Save as a file…") { isExporting = true }
      }
      if phase != .live {
        Button(meeting.notes == nil ? "Write notes" : "Write notes again") {
          // Nothing is lost when there are no notes yet, so there is nothing to ask.
          if meeting.notes == nil {
            MeetingActions.writeNotes(id, in: model)
          } else {
            isConfirmingRewrite = true
          }
        }
        .disabled(phase == .processing || meeting.segments.isEmpty)
        Divider()
      }
      Button("Delete meeting", role: .destructive) { deleting = meeting }
    }
  }

  private func header(_ meeting: Meeting, phase: MeetingPhase) -> some View {
    VStack(alignment: .leading, spacing: Spaces.Space.s) {
      MeetingInlineText(text: meeting.title, style: .pageTitle, label: "Meeting title") { title in
        edit { $0.title = title }
      }
      Text(facts(meeting, phase: phase))
        .spacesText(.body, color: Spaces.Color.textSecondary)
      if !meeting.attendees.isEmpty {
        Text("With \(meeting.attendees.formatted(.list(type: .and)))")
          .spacesText(.caption, color: Spaces.Color.textSecondary)
          .lineLimit(2)
          .accessibilityLabel("Invited: \(meeting.attendees.formatted(.list(type: .and)))")
      }
      MeetingTagEditor(tags: meeting.tags, startsEditing: preset.editsTags) { typed in
        edit { $0.tags = MeetingsLogic.adding(typed, to: $0.tags) }
      } onRemove: { tag in
        edit { $0.tags.removeAll { $0 == tag } }
      } leading: {
        if phase == .processing { Badge("Writing notes…", tone: .accent) }
      }
    }
  }

  private func facts(_ meeting: Meeting, phase: MeetingPhase) -> String {
    let day = meeting.startedAt.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    let time = meeting.startedAt.formatted(date: .omitted, time: .shortened)
    let length = phase == .live ? nil : MeetingsLogic.length(meeting.duration)
    return [day, time, length].compactMap { $0 }.joined(separator: " · ")
  }

  // MARK: Actions

  private func copyMarkdown(_ meeting: Meeting) {
    MeetingActions.copy(meeting.markdown())
    toast = Toast("Copied")
  }

  private func copyTranscript(_ meeting: Meeting) {
    MeetingActions.copy(meeting.transcriptText)
    toast = Toast("Transcript copied")
  }
}

// MARK: - Tags

/// The tags of a meeting as chips that can be removed, and a way to add more.
private struct MeetingTagEditor<Leading: View>: View {
  let tags: [String]
  let startsEditing: Bool
  let onAdd: (String) -> Void
  let onRemove: (String) -> Void
  @ViewBuilder let leading: Leading

  @State private var isAdding = false
  @State private var draft = ""
  @FocusState private var isFocused: Bool

  var body: some View {
    MeetingFlow(lineSpacing: Spaces.Space.s) {
      leading
      ForEach(tags, id: \.self) { tag in
        Button {
          onRemove(tag)
        } label: {
          HStack(spacing: Spaces.Space.xs) {
            Text(tag)
            Image(systemName: "xmark")
              .imageScale(.small)
              .foregroundStyle(Spaces.Color.textTertiary)
          }
          .spacesText(.captionStrong, color: Spaces.Color.textSecondary)
          .modifier(MeetingChip(fill: Spaces.Color.surfaceSelected))
        }
        .buttonStyle(.plain)
        .help("Remove this tag")
        .accessibilityLabel("Remove tag \(tag)")
      }
      if isAdding {
        TextField("", text: $draft, prompt: Text("Tag name").foregroundStyle(Spaces.Color.textTertiary))
          .textFieldStyle(.plain)
          .spacesText(.caption, color: Spaces.Color.textPrimary)
          .focused($isFocused)
          .focusEffectDisabled()
          .frame(width: MeetingsMetrics.tagField)
          .modifier(MeetingChip(fill: Spaces.Color.raised, border: Spaces.Color.borderStrong))
          .onSubmit {
            if !MeetingsLogic.tags(from: draft).isEmpty { onAdd(draft) }
            draft = ""
          }
          .onChange(of: isFocused) { _, focused in
            if !focused, !startsEditing { close() }
          }
          .onAppear { isFocused = true }
          .onExitCommand(perform: close)
          .accessibilityLabel("New tag")
      } else {
        Button {
          isAdding = true
        } label: {
          Label("Add tag", systemImage: "plus")
            .labelStyle(MeetingChipLabel())
            .spacesText(.caption, color: Spaces.Color.textTertiary)
            .modifier(MeetingChip(fill: .clear))
        }
        .buttonStyle(.plain)
      }
    }
    .onAppear { isAdding = startsEditing }
  }

  private func close() {
    if !MeetingsLogic.tags(from: draft).isEmpty { onAdd(draft) }
    draft = ""
    isAdding = false
  }
}

/// The small rounded box of a tag.
private struct MeetingChip: ViewModifier {
  let fill: SwiftUI.Color
  var border: SwiftUI.Color = .clear

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: Spaces.Radius.small, style: .continuous)
    content
      .lineLimit(1)
      .padding(.horizontal, Spaces.Space.s)
      .frame(minHeight: MeetingsMetrics.tagHeight)
      .background(fill, in: shape)
      .overlay { shape.strokeBorder(border, lineWidth: Spaces.Stroke.hairline) }
      .contentShape(shape)
  }
}

private struct MeetingChipLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: Spaces.Space.xs) {
      configuration.icon.imageScale(.small)
      configuration.title
    }
  }
}

// MARK: - Export

/// The meeting as a Markdown file, for "Save as…".
private struct MeetingMarkdownFile: FileDocument {
  static let type = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
  static let readableContentTypes = [type, UTType.plainText]

  var text: String

  init(text: String) {
    self.text = text
  }

  init(configuration: ReadConfiguration) throws {
    text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(text.utf8))
  }
}

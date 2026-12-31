import DeliaAudio
import DeliaCore
import SwiftUI

/// Home (Mac design 6, 12): at most one problem card, the mascot, one big Record button with the shortcut and the
/// microphone under it, one quiet line while Delia gets ready, a quiet AI assistant setup link, today's meetings while macOS allows the calendar (calendar
/// R11), the five newest notes, and once a call is ready Ask about your calls (ask R3). Never a step list. Its first showing
/// after setup, with nothing else in the way, asks macOS for the calendar, once (calendar R9).
struct HomePage: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        ScrollViewReader { proxy in home(proxy) }
    }

    private func home(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ProblemCard(runtime: runtime).padding(.bottom, 8)
                Recorder(runtime: runtime, library: library).padding(.top, 16)
                VStack(spacing: 4) {
                    Button { runtime.ui.openSettings(.aiApps, using: openSettings) } label: {
                        Label(S.mcpOpenAssistants(), systemImage: "link")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("assistant-entry-home")
                    Text(S.mcpAssistantsIntro()).font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 24)
                MeetingsView(runtime: runtime)
                RecentNotes(library: library, recording: runtime.feed.summary?.noteID, transcription: runtime.transcription).padding(.top, 40)
                // Ask R3, Ruling 11: only once the library holds a ready call, so a new user's Home stays as it is.
                if !library.callIDs.isEmpty { AskView(runtime: runtime, scope: .calls, scroll: proxy).padding(.top, 32) }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 32).padding(.top, 16).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(S.appName())
        // Read through observation, so a state of the calendar's moment changing while Home shows asks then; never a timer.
        .onChange(of: calendarAskDue(runtime), initial: true) { Task { await runtime.calendar.askIfDue { calendarAskDue(runtime) } } }
    }
}

/// Whether Home may ask macOS for the calendar now (calendar R9): setup complete, Get started clicked, the microphone's and the
/// call sound's dialogs answered, the window on screen on Home with no sheet on it, no program chooser of Settings › AI apps
/// and no app-modal dialog, nothing recording or starting, and no check launch. Export, Import and a clip's save open as
/// sheets on the window, or app-modal without one.
@MainActor func calendarAskDue(_ runtime: AppRuntime) -> Bool {
    let permissions = runtime.permissions, asking: [PermissionController.State] = [.pending, .checking]
    return calendarAskDue(setupComplete: runtime.setup.isComplete, welcomed: runtime.appSettings.value.welcomed,
                          audioAnswered: !asking.contains(permissions.microphone) && !asking.contains(permissions.system),
                          homeShown: runtime.ui.windowOnScreen && (runtime.library.selection ?? .page(.home)) == .page(.home),
                          idle: runtime.recording.state == .idle,
                          checkLaunch: isCheckLaunch(ProcessInfo.processInfo.arguments), dialogOpen: runtime.ui.sheets > 0 || runtime.aiApps.choosing > 0 || NSApp?.modalWindow != nil)
}

/// The one problem that matters now, with its one button (setup R20, R21).
private struct ProblemCard: View {
    let runtime: AppRuntime
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let permissions = runtime.permissions
        if let problem = homeProblem(microphoneDenied: permissions.microphoneAccess.needsSettings, callSoundDenied: permissions.systemAccess.needsSettings,
                                     recordCallSound: runtime.appSettings.value.recordCallSound,
                                     soundSystemStopped: permissions.soundSystemStopped || runtime.recording.notice == .soundSystemStopped,
                                     steps: runtime.setup.states) {
            let mode = runtime.mascot.colours.mode(scheme)
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle").font(.title3).foregroundStyle(hexColor(mode.recording)).accessibilityHidden(true)
                Text(problem.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                switch problem.action { // the button whole, the sentence wrapping beside it
                case .openSettings(let source)?: Button(S.captureOpenSettings()) { permissions.openSettings(source) }.fixedSize()
                case .retry(let ids)?: Button(S.homeTryAgain()) { ids.forEach(runtime.setup.retry) }.fixedSize()
                case nil: EmptyView()
                }
            }
            .padding(14)
            .background(hexColor(mode.surface), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(contrast == .increased ? hexColor(mode.text) : .secondary.opacity(0.25)) }
            .accessibilityElement(children: .contain)
        }
    }
}

/// Home needs its own reads only while the island cannot supply them for this recording (recording R36, R40).
enum HomeLevelSource: Equatable {
    case off, island, home(String)

    @MainActor init(noteID: String?, visible: Bool, state: RecordingController.State, paused: Bool, island: IslandController) {
        guard visible, state == .recording, !paused, let noteID else { self = .off; return }
        self = island.levelNoteID == noteID ? .island : .home(noteID)
    }

    @MainActor func reading(island: IslandController, local: (id: String, sources: [SourceSnapshot])?) -> [SourceSnapshot]? {
        let sources: [SourceSnapshot]? = switch self {
        case .off: nil
        case .island: island.levelsUnavailable ? nil : island.sources
        case .home(let id): local?.id == id ? local?.sources : nil
        }
        // A read before the writer has started gives no samples. Keep known connections and warnings.
        guard let sources, !sources.isEmpty else { return nil }
        return sources
    }
}

/// The mascot, Record or Stop, and what goes with them: the shortcut, the microphone, the getting-ready line, and while
/// recording the time, Pause and each source's level.
private struct Recorder: View {
    let runtime: AppRuntime
    let library: NotesLibrary
    @Environment(\.colorScheme) private var scheme
    @State private var levels: (id: String, sources: [SourceSnapshot])?
    var body: some View {
        let recording = runtime.recording, mode = runtime.mascot.colours.mode(scheme)
        let active = recording.state != .idle, visible = runtime.ui.windowOnScreen
        let reader = HomeLevelSource(noteID: runtime.feed.summary?.noteID, visible: visible, state: recording.state,
                                     paused: recording.pauseState == .paused, island: runtime.island)
        let live = reader.reading(island: runtime.island, local: levels)
        let sources = (live ?? recording.snapshots).filter { $0.info.kind == .microphone || runtime.appSettings.value.recordCallSound }
        // The call's sound turned off has no lines; the sound system's own failure is Home's card, not a source's line.
        let kinds = CaptureSource.allCases.filter { $0 == .microphone || runtime.appSettings.value.recordCallSound }
        let permissions = runtime.permissions
        let checkFailed: (CaptureSource) -> Bool = { kind in
            !permissions.soundSystemStopped && (kind == .microphone ? permissions.microphone : permissions.system) == .unavailable
        }
        VStack(spacing: 0) {
            MascotView(art: runtime.mascot.art, colours: runtime.mascot.colours, presence: runtime.mascot.presence,
                       state: !active ? .idle : recording.pauseState == .paused ? .paused : .listening(level: live == nil ? 0 : sources.map(\.level).max() ?? 0),
                       visible: visible, label: active ? S.islandMascotRecording() : S.appName())
                .frame(width: 92, height: 92)
            HStack(spacing: 12) {
                Button { toggleRecording(runtime, library) } label: {
                    Label(active ? S.recordStop() : S.recordStart(), systemImage: active ? "stop.fill" : "circle.fill")
                }
                .buttonStyle(PillButtonStyle(fill: hexColor(active ? mode.recording : mode.accent), ink: hexColor(scheme == .dark ? mode.bg : mode.surface)))
                .disabled(recording.stopAsked || (!active && !recording.canStart))
                if recording.state == .recording {
                    Button(recording.pauseState == .paused ? S.recordResume() : S.recordPause()) {
                        if recording.pauseState == .paused { recording.resume() } else { recording.pause() }
                    }
                    .controlSize(.large).buttonBorderShape(.capsule)
                }
            }
            .padding(.top, 24)
            Group {
                if active, let summary = runtime.feed.summary {
                    ElapsedText(startMs: summary.startMs, endMs: recording.stopMs, paused: recording.pauseState == .paused, visible: visible,
                                font: .callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(runtime.recordShortcut.display).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 10)
            if active {
                VStack(spacing: 10) {
                    // Each source's lines stay together: its level, then its warnings, each naming that source.
                    ForEach(kinds, id: \.self) { kind in
                        let snapshot = sources.first { $0.info.kind == kind }
                        LevelRow(name: kind == .microphone ? S.recordSourceMicrophone() : S.recordSourceSystem(),
                                 level: snapshot.flatMap { $0.connected ? (live == nil ? 0 : $0.level) : nil }, tint: hexColor(mode.accent))
                        ForEach(sourceWarnings(kind, snapshot: snapshot, checkFailed: checkFailed(kind)), id: \.self) {
                            Text($0).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: 320).padding(.top, 20)
            }
            MicrophoneButton(runtime: runtime).padding(.top, active ? 14 : 18)
            VStack(spacing: 6) {
                MicrophoneLines(runtime: runtime, tipNote: runtime.feed.summary?.noteID)
                if recording.notice != .soundSystemStopped { RecordingNotice(recording: recording) }
                if !active { ForEach(kinds.flatMap { sourceWarnings($0, snapshot: nil, checkFailed: checkFailed($0)) }, id: \.self) { Text($0) } }
                if permissions.microphone == .muted { Text(S.captureMicMuted()) }
            }
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 10)
            if active || recording.canStart {
                ReadyLineView(runtime: runtime).padding(.top, 16)
            } else if recording.notice != .setupWaiting {
                Text(S.captureSetupWait()).font(.callout).foregroundStyle(.secondary).padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: reader) {
            guard case .home(let id) = reader else { levels = nil; return }
            while !Task.isCancelled {
                let read = try? await runtime.recording.readLevels()
                guard !Task.isCancelled else { return }
                levels = read.map { (id, $0) }
                do { try await Task.sleep(for: .milliseconds(runtime.mascot.presence.levelIntervalMs)) } catch { return }
            }
        }
    }
}

/// One source's level with its plain name; "Not connected" when it is not.
private struct LevelRow: View {
    let name: String
    let level: Float?
    let tint: Color
    var body: some View {
        HStack(spacing: 10) {
            Text(name).font(.callout).foregroundStyle(.secondary).frame(width: 120, alignment: .trailing)
            if let level {
                ProgressView(value: Double(min(max(level, 0), 1)), total: 1).tint(tint).accessibilityLabel(name)
            } else {
                Text(S.recordSourceOff()).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// While Delia gets ready to write notes, one calm line with a thin bar; "Ready" once, which fades (setup R13); then the same line
/// while On this Mac's file downloads (summary R30).
private struct ReadyLineView: View {
    let runtime: AppRuntime
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let setup = runtime.setup
        let line = readyLine(steps: setup.states, percent: { setup.percent($0) }, readyAtLaunch: setup.readyAtLaunch, faded: runtime.ui.readyFaded,
                             summaries: runtime.onThisMac.percent)
        Group {
            switch line {
            case .preparing(let done): progress(S.homeGettingReady(), done)
            case .summaries(let percent): progress(S.summaryLocalPreparingMac(String(percent)), Double(percent) / 100)
            case .ready:
                Label(S.setupReady(), systemImage: "checkmark").font(.callout).foregroundStyle(.secondary)
                    .transition(.opacity)
                    .task {
                        // shortcut: the island's notes-ready hide time; a timing of its own when the two need to differ.
                        do { try await Task.sleep(for: .milliseconds(runtime.mascot.presence.readyHideMs)) } catch { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: Double(runtime.mascot.presence.readyFadeMs) / 1000)) { runtime.ui.readyFaded = true }
                    }
            case .hidden:
                EmptyView()
            }
        }
        .frame(minHeight: 36, alignment: .top)
    }
    private func progress(_ text: String, _ done: Double) -> some View {
        VStack(spacing: 8) {
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            ProgressView(value: done, total: 1).frame(width: 220).controlSize(.small).accessibilityLabel(text)
        }
    }
}

/// The five newest notes as plain rows, each with its start, length and status or the stage it is transcribed at (note R7, R24),
/// and All notes.
private struct RecentNotes: View {
    let library: NotesLibrary
    /// The recording in progress (`statusText`).
    let recording: String?
    let transcription: TranscriptionApp
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(S.homeRecent()).font(.headline)
                Spacer()
                Button(S.homeAllNotes()) { library.selection = .page(.notes) }.buttonStyle(.borderless).foregroundStyle(.tint)
            }
            .padding(.bottom, 8)
            if library.rows.isEmpty {
                Text(library.listFailed ? S.notesErrorList() : S.homeNoNotes()).foregroundStyle(.secondary).padding(.vertical, 10)
            }
            ForEach(Array(library.rows.prefix(5).enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                Button { library.selection = .note(row.id) } label: {
                    HStack(spacing: 12) {
                        Text(row.header.title).lineLimit(1)
                        Spacer(minLength: 12)
                        let waiting = transcription.pendingByNote, call = transcription.callOn
                        let running = runningProgress(row.header, transcription.progress.last, waiting: waiting, call: call)
                        Text(rowLine(row.header, day: true, recording: recording, running: running,
                                     paused: pausedForCall(row.header, waiting: waiting, call: call)))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .contextMenu { NoteRowMenu(library: library, row: row) }
                .noteAccessibilityActions(row, library: library)
            }
        }
    }
}

/// A large capsule in one colour, for Record and Get started; pressed, it dims; with Increase Contrast it has an edge.
struct PillButtonStyle: ButtonStyle {
    let fill: Color
    let ink: Color
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold)).foregroundStyle(ink)
            .padding(.horizontal, 34).frame(minHeight: 52)
            .background(fill.opacity(configuration.isPressed ? 0.8 : enabled ? 1 : 0.5), in: Capsule())
            .overlay { if contrast == .increased { Capsule().stroke(ink, lineWidth: 2) } }
            .contentShape(Capsule())
    }
}

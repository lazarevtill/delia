import AppKit
import ServiceManagement
import SwiftUI

/// One destination for keyboard and VoiceOver navigation. Standalone section previews have no host window.
struct SettingsFocus {
    let keyboard: FocusState<UIState.SettingsSection?>.Binding
    let spoken: AccessibilityFocusState<UIState.SettingsSection?>.Binding
    let visibility: @MainActor (UIState.SettingsSection, Bool) -> Void
}
extension View {
    @ViewBuilder func settingsTarget(_ section: UIState.SettingsSection, _ focus: SettingsFocus?) -> some View {
        if let focus {
            self.focused(focus.keyboard, equals: section).accessibilityFocused(focus.spoken, equals: section)
                .onScrollVisibilityChange(threshold: 1) { focus.visibility(section, $0) }
        } else { self }
    }
}

/// Settings, the standard macOS Settings window (⌘, and the app menu): the version (setup R25) with Delia's own updates in a build
/// that has them (updates R1, R4, R5); Recording, the microphone and the call's sound
/// (recording R41) and meeting detection's switches (detection R6); optional speaker labels (recording R33); Calendar, what macOS allows of it (calendar R9); Recordings' audio, the most audio kept and the days kept
/// (recording R43); Webhook, its address, format, Test and Remove (webhook R1, R3); Summaries, who writes them, and Templates
/// (summary R12, R13, R19, R20); AI apps, its switch and each app's Connect and Copy (mcp R1); Hide filler words (fillers R2); Vocabulary
/// (vocabulary R1); Collections (collections R1, R2, R6); Shortcut, Record and Stop's (recording R28); General, launch at login
/// (setup R19) and the ready notification (recording R44); and
/// Troubleshooting, the setup steps (setup R14), closed unless a step failed.
struct SettingsPage: View {
    let runtime: AppRuntime
    /// What the last change of the shortcut, or its registration, ran into.
    @State private var problem: String?
    /// Summaries' address, AI and key as typed and not saved, for as long as Settings shows.
    @State private var summaryDrafts = SummaryDrafts()
    @State private var contentSize: CGSize = .zero
    @State private var visible: Set<UIState.SettingsSection> = []
    @FocusState private var keyboard: UIState.SettingsSection?
    @AccessibilityFocusState private var spoken: UIState.SettingsSection?
    private struct Destination: Equatable {
        let request: UIState.SettingsRequest?
        let size: CGSize
    }
    var body: some View {
        ScrollViewReader { scroller in
            let target = Destination(request: runtime.ui.settingsRequest, size: contentSize)
            form(scroller)
                .onScrollGeometryChange(for: CGSize.self) { $0.contentSize } action: { _, size in contentSize = size }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { runtime.ui.settingsRequest = nil }
                }
                .onDisappear { runtime.ui.settingsRequest = nil }
                .task(id: target) {
                    guard let requested = target.request, target.size.height > 0 else { return }
                    await Self.reveal(requested, in: runtime.ui, attempts: windowSizes.settingsRevealAttempts,
                                      scroll: { scroller.scrollTo(requested.section, anchor: .top) },
                                      visible: { visible.contains(requested.section) },
                                      focus: { keyboard = requested.section; spoken = requested.section },
                                      settle: { try await Task.sleep(for: .milliseconds(windowSizes.settingsLayoutMs)) })
                }
        }
    }
    /// A grouped form can lose an early scroll. Keep the request through the next layout and move
    /// focus only when its control is in view. A new size restarts this task. A user scroll cancels it.
    static func reveal(_ request: UIState.SettingsRequest, in ui: UIState, attempts: Int,
                       scroll: () -> Void, visible: () -> Bool, focus: () -> Void,
                       settle: () async throws -> Void) async {
        func current() -> Bool { !Task.isCancelled && ui.settingsRequest == request }
        do {
            try await settle()
            for _ in 0..<attempts {
                guard current() else { return }
                scroll()
                try await settle()
                guard current() else { return }
                if visible() { focus(); break }
            }
            if current() { ui.settingsRequest = nil }
        } catch { return }
    }
    private func form(_ scroller: ScrollViewProxy) -> some View {
        let focus = SettingsFocus(keyboard: $keyboard, spoken: $spoken) { section, shown in
            if shown { visible.insert(section) } else { visible.remove(section) }
        }
        return Form {
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text(S.appName() + " " + version).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let updates = runtime.updates {
                UpdateRows(updates: updates, ui: runtime.ui, work: runtime.settingsWork, auto: runtime.appSettings.value.autoUpdate)
            }
            Section(S.settingsRecording()) {
                MicrophonePicker(runtime: runtime)
                Toggle(S.settingsCallSound(), isOn: Binding(get: { runtime.appSettings.value.recordCallSound },
                                                            set: { on in runtime.settingsWork.run { await runtime.choose { $0.recordCallSound = on } } }))
                let detecting = runtime.appSettings.value.detectMeetings
                Explained(S.settingsDetectMeetingsDetail()) {
                    Toggle(S.settingsDetectMeetings(), isOn: Binding(get: { detecting },
                                                                     set: { on in runtime.settingsWork.run { await runtime.choose { $0.detectMeetings = on } } }))
                }
                // Automatic recording acts only while detection is on, so it shows off and disabled while detection is off.
                Explained(S.settingsRecordMeetingsDetail()) {
                    Toggle(S.settingsRecordMeetings(), isOn: Binding(get: { detecting && runtime.appSettings.value.recordMeetings },
                                                                     set: { on in runtime.settingsWork.run { await runtime.choose { $0.recordMeetings = on } } }))
                        .disabled(!detecting)
                }
                if [.choiceNotSaved, .microphoneWatchFailed, .lookupStalled].contains(runtime.recording.notice) {
                    RecordingNotice(recording: runtime.recording).font(.caption)
                }
            }
            FastSpeakerSection(model: runtime.transcription.fastSpeakers)
            CalendarSection(runtime: runtime)
            AudioRetentionSection(runtime: runtime)
            WebhookSection(runtime: runtime)
            SummariesSection(runtime: runtime, drafts: summaryDrafts, focus: focus)
                .id(UIState.SettingsSection.summaries)
            TemplatesSection(runtime: runtime)
            AiAppsSection(apps: runtime.aiApps, work: runtime.settingsWork, ui: runtime.ui, scroller: scroller, focus: focus)
                .id(UIState.SettingsSection.aiApps)
            FillersSection(runtime: runtime)
            VocabularySection(vocabulary: runtime.vocabulary, work: runtime.settingsWork)
            CollectionsSection(collections: runtime.collections, templates: runtime.templates)
            Section(S.settingsShortcutSection()) {
                // The setting is observed, so a saved change shows at once.
                Explained(S.settingsShortcutHint(), S.settingsShortcutDetail()) {
                    HStack {
                        Text(S.settingsShortcut()).accessibilityHidden(true) // the field's own label
                        Spacer()
                        ShortcutRecorder(shortcut: runtime.recordShortcut) { change($0) }.frame(width: 160)
                    }
                }
                if let problem { Text(problem).font(.caption) }
            }
            LaunchAtLoginSection(login: runtime.login, work: runtime.settingsWork, ready: ReadyNotificationRows(runtime: runtime))
            // Opened by itself for a failed step, it is scrolled into view, as Settings is taller than a laptop's screen.
            Troubleshooting(setup: runtime.setup, focus: focus) {
                guard runtime.ui.settingsRequest == nil else { return }
                runtime.ui.settingsRequest = .init(section: .troubleshooting)
            }
        }
        .formStyle(.grouped)
        // Delete collection asks once (collections R6); its notes stay, in no collection.
        .alert(runtime.collections.deleteAsked.map { S.settingsCollectionsDeleteAskMac($0.name) } ?? "",
               isPresented: Binding(get: { runtime.collections.deleteAsked != nil }, set: { if !$0 { runtime.collections.deleteAsked = nil } }),
               presenting: runtime.collections.deleteAsked) { asked in
            Button(S.settingsCollectionsDelete(), role: .destructive) { runtime.collections.change(.delete(id: asked.id)) }
            Button(S.noteCancel(), role: .cancel) {}
        }
        .frame(width: 480)
        // Taller than a laptop's screen in all, so it scrolls in a window that fits one, and can be made taller.
        .frame(minHeight: 420, idealHeight: 640)
        .onAppear {
            // A shortcut that could not be registered is tried again each time Settings shows.
            guard runtime.hotKeys.current == nil else { return }
            problem = runtime.installHotKey() ? nil : S.settingsShortcutInUse(runtime.recordShortcut.display)
        }
    }
    /// Registered first, saved while both registrations exist, then the old one is released (recording R28).
    private func change(_ shortcut: Shortcut) {
        runtime.settingsWork.run {
            switch await runtime.hotKeys.use(shortcut, persist: { try await runtime.appSettings.update { $0.recordShortcut = shortcut } }) {
            case nil: problem = nil
            case .persist?: problem = S.settingsShortcutNotSaved()
            case .taken?, .handler?: problem = S.settingsShortcutInUse(shortcut.display)
            }
        }
    }
}

/// A control of Settings with the sentences that explain it under it, as one row of the form.
struct Explained<Control: View>: View {
    let sentences: [String]
    let control: Control
    init(_ sentences: String..., @ViewBuilder control: () -> Control) { self.sentences = sentences; self.control = control() }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            control
            ForEach(sentences, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// The standard speaker engine is always available. Nemotron is downloaded only from this section.
struct FastSpeakerSection: View {
    let model: FastSpeakers

    var body: some View {
        let size = ByteCountFormatter.string(fromByteCount: Int64(model.size), countStyle: .file)
        Section(S.settingsVoicesLabel()) {
            Explained(S.settingsVoicesDetail(size), S.settingsVoicesCapacity()) {
                switch model.activity {
                case .idle:
                    VStack(alignment: .leading, spacing: 6) {
                        if model.files == .installed && !model.needsRepair {
                            Toggle(S.settingsVoicesUse(), isOn: Binding(get: { model.enabled }, set: model.enable))
                        } else {
                            Button(downloadLabel) { model.download() }
                        }
                        if model.files != .absent || model.needsRepair {
                            Button(S.settingsVoicesRemove()) { model.remove() }
                        }
                    }
                    .disabled(model.inUse)
                case .downloading(let percent):
                    ProgressView(value: Double(percent), total: 100) { Text(S.settingsVoicesProgress(String(percent))) }
                    Button(S.settingsVoicesStop()) { model.stop() }
                case .checking, .saving, .stopping, .removing:
                    ProgressView().controlSize(.small).accessibilityLabel(S.settingsVoicesLabel())
                }
            }
            if model.inUse { Text(S.settingsVoicesBusy()).font(.caption).foregroundStyle(.secondary) }
            if let problem { Text(problem).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var downloadLabel: String {
        if model.needsRepair { return S.settingsVoicesRepair() }
        if model.files == .partial { return S.settingsVoicesResume() }
        return S.settingsVoicesDownload()
    }

    private var problem: String? {
        switch model.issue {
        case .space: S.settingsVoicesSpace()
        case .download: S.settingsVoicesFailed()
        case .load: S.settingsVoicesLoad()
        case .save: S.settingsVoicesSave()
        case .remove: S.settingsVoicesCleanup()
        case nil: nil
        }
    }
}

/// Hide filler words in transcripts (fillers R2), saved before it is taken; the note page and Export follow it at once. A
/// change that cannot be saved changes nothing and says so here; a recording never hears of it.
private struct FillersSection: View {
    let runtime: AppRuntime
    @State private var failed = false
    var body: some View {
        Section(S.noteTabTranscript()) {
            Explained(S.settingsFillersDetail()) {
                Toggle(S.settingsFillers(), isOn: Binding(get: { runtime.appSettings.value.hideFillers }, set: { on in
                    runtime.settingsWork.run {
                        do { try await runtime.appSettings.update { $0.hideFillers = on }; failed = false }
                        catch { appLog.error("settings-save-failed"); failed = true }
                    }
                }))
            }
            if failed { Text(S.captureChoiceNotSaved()).font(.caption) }
        }
    }
}

/// The setup steps with Run again, Retry and Skip (setup R14), closed by default; a failed step opens it, and a line
/// says the step below tells what to do.
private struct Troubleshooting: View {
    let setup: SetupController
    let focus: SettingsFocus
    /// Brings the section into view.
    let reveal: () -> Void
    @State private var open = false
    var body: some View {
        let failed = setup.states.contains { if case .failed = $0.1 { true } else { false } }
        Section {
            Unfold(title: S.settingsTroubleshooting(), open: open) { open.toggle() }
                .settingsTarget(.troubleshooting, focus)
            if open {
                // Once the opened section is there to scroll to.
                if failed { Text(S.settingsTroubleshootingFailed()).font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).onAppear(perform: reveal) }
                StepList(setup: setup)
            }
        }
        .id(UIState.SettingsSection.troubleshooting)
        .onChange(of: failed, initial: true) { if failed { open = true } }
    }
}

/// A title in a form that shows or hides the rows under it: a button of its own, not a disclosure group, whose triangle an
/// accessibility press, as VoiceOver's, does not open in a grouped form. VoiceOver hears whether it is open.
struct Unfold: View {
    let title: String
    let open: Bool
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            Label { Text(title) } icon: { Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true) }
        }
        .buttonStyle(.borderless)
        .accessibilityValue(open ? S.settingsExpandedMac() : S.settingsCollapsedMac())
    }
}

/// The launch-at-login switch shows macOS's own status, read again each time it shows, with one quiet line naming it.
/// While macOS waits for the user's approval in Login Items, the switch is off and disabled, and a card opens Login Items.
struct LaunchAtLoginSection: View {
    let login: LaunchAtLogin
    /// Where the switch's change runs, so Quit waits for it.
    let work: SettingsWork
    /// The rest of General in Settings: the ready notification's switch (recording R44); none in a test of this switch alone.
    var ready: ReadyNotificationRows?
    var body: some View {
        Section(S.settingsGeneral()) {
            // The change is saved before it is taken, on the settings worker; the switch shows the status it leaves.
            Explained(S.settingsLaunchAtLoginStatus(loginStatusText(login.status))) {
                Toggle(S.settingsLaunchAtLogin(), isOn: Binding(get: { login.isOn }, set: { on in work.run { await login.set(on) } }))
                    .disabled(login.requiresApproval)
            }
            if login.requiresApproval {
                Text(S.settingsLaunchAtLoginMacOff())
                Button(S.settingsLaunchAtLoginOpenLoginItems()) { login.openLoginItems() }
            }
            if login.registrationFailed { Text(S.settingsLaunchAtLoginFailed()).font(.caption) }
            if let ready { ready }
        }
        .onAppear { login.refresh() }
    }
}

/// What macOS has for Delia at login, in plain words; `.notFound` is not an ordinary Off.
func loginStatusText(_ status: SMAppService.Status) -> String {
    switch status {
    case .enabled: S.settingsLaunchAtLoginEnabled()
    case .requiresApproval: S.settingsLaunchAtLoginApproval()
    case .notFound: S.settingsLaunchAtLoginNotFound()
    default: S.settingsLaunchAtLoginOff()
    }
}

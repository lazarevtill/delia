// Spec: docs/specs/summary.md
// Summary under My notes (R1, R2, R14 to R18, R20 to R23): the template, the language, Write summary or Write again, and,
// before any click, what goes where: nothing for Apple Intelligence, else a service's name, the AI server on this Mac, or
// another server's host; while the summary has a task ticked, that Write again replaces it. While a run goes on, "Writing…"
// and Cancel; while it waits for Apple Intelligence, "Waiting for Apple Intelligence…", Cancel and the card of its state. Why the last run wrote
// nothing is one card with one sentence and at most one button. Then the summary, Write a task list and Write an email after
// the call, each answer with Copy and its tasks ticked on a click; the email also with Open in Mail; and Suggest speaker
// names while a speaker has the name Delia gave it, whose answer shows beside the speakers. Nothing is written or sent
// without a click.

import AppKit
import DeliaCore
import DeliaStore
import SwiftUI

/// Ruling 12: Summary shows on a ready note with transcript lines, or with My notes that hold text, drafts included.
func summaryShown(_ note: StoredNote, myNotes: String) -> Bool {
    note.header.status == .ready && (!note.body.lines.isEmpty || !whiteSpaceTrimmed(myNotes).isEmpty)
}
/// Summary takes the larger share of the column once it has something to read or say: a saved answer, a run going on, or
/// why the last one wrote nothing. Before that it is its heading and Write summary under My notes.
@MainActor func summaryNeedsRoom(_ runtime: AppRuntime, _ id: String) -> Bool {
    if runtime.summaries.running[id] != nil || runtime.summaries.problems[id] != nil || runtime.library.askOpen == id { return true }
    guard case .file(let file)? = runtime.noteSummary.file(id) else { return false }
    return file.summary != nil || !file.followUps.isEmpty
}

struct SummaryView: View {
    let runtime: AppRuntime
    let note: StoredNote
    /// Summary has its own side of the column: the answers scroll under the heading and Write summary, which stay.
    let roomy: Bool
    /// A test sets Increase Contrast through this, as it cannot set the system's; the app reads the system's.
    var increasedContrast: Bool? = nil
    /// R16: the template the user chose for this note, and the saved summary's time when they chose it; nil follows the
    /// start. The page keeps it above Summary's two layouts, so entering the split or leaving it keeps the choice.
    @Binding var picked: PickedTemplate?
    /// R18: a refused tick, said beside the answer it was for, by its slot.
    @State private var refusals: [String: String] = [:]
    /// The answer, by its slot, and the text Copy put on the pasteboard last; the email's text too long for a mail link.
    @State private var copied: (key: String, text: String)?
    @State private var mailLong: String?
    /// The email Open in Mail took when the call's people could not be saved first, so nothing opened.
    @State private var mailUnsaved: String?
    @FocusState private var focusedAction: String?
    @AccessibilityFocusState private var spokenAction: String?
    /// A request to restore focus survives the scroll that brings the lazy controls back.
    private struct ReturnTarget: Equatable { let note: String; let kind: String }
    @State private var returning: ReturnTarget?
    private enum Anchor { case controls }
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var strong: Bool { increasedContrast ?? (contrast == .increased) }

    var body: some View {
        let id = note.header.id, runner = runtime.summaries
        let read = runtime.noteSummary.file(id), file: SummaryFile? = if case .file(let file)? = read { file } else { nil }
        let run = runner.running[id]
        VStack(alignment: .leading, spacing: 8) {
            Text(S.summaryHeadingMac()).font(.headline).accessibilityAddTraits(.isHeader)
            if read == .newer {
                Text(S.summaryErrorNewerMac()).font(.caption)
            } else if read != nil {
                controls(file, run: run)
            }
            if !roomy { askRow(under: false) }
            // The one scroll of this side: the answers, under Write summary, which stays in view, and Ask about this call, which
            // stays with its fold also while the summary file is not read or a newer Delia wrote it.
            if roomy {
                let mode = runtime.mascot.colours.mode(scheme)
                ScrollViewReader { proxy in
                    let target = revealTarget
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if let file { answers(file, running: run != nil, proxy: proxy) }
                            askRow(under: file != nil, scroll: proxy)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                        .scrollBounceBehavior(.basedOnSize)
                        // The answers' one card, drawn once around them on the note's surface, outlined under Increase Contrast.
                        .background(hexColor(mode.surface), in: RoundedRectangle(cornerRadius: 8))
                        .overlay { if strong { RoundedRectangle(cornerRadius: 8).strokeBorder(hexColor(mode.text), lineWidth: 1) } }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        // A follow-up asked for comes into view once the answer its run saved is read, with no animation, also
                        // when its note shows again after the save; one whose run saves nothing scrolls nowhere.
                        .task(id: target) {
                            guard let target else { return }
                            // Let the scroll finish layout. A change of page or request cancels this work, and a
                            // replacement request must never be cleared by a previous answer.
                            await Task.yield()
                            guard !Task.isCancelled, revealTarget == target else { return }
                            if target.step == .reveal { proxy.scrollTo(target.request.kind, anchor: .top) }
                            runtime.noteSummary.revealing[target.note] = nil
                        }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: roomy ? .infinity : nil, alignment: .top)
        // R16: read when the page shows the note, and again after each save or tick of its summary file.
        .task(id: runner.saved[id, default: 0]) { runtime.noteSummary.open(id) }
        .onChange(of: id) { returning = nil }
    }

    /// The template, Write summary or the run with its Cancel, what goes where, and why the last run wrote nothing. Only a
    /// card, which shows on Summary's own side of the split, holds its text to its whole height: a text that did so in the page
    /// itself, beside a loaded recording's player, made the window lay itself out again and again until AppKit stopped the app.
    @ViewBuilder private func controls(_ file: SummaryFile?, run: (job: SummaryJob, phase: RunPhase)?) -> some View {
        let id = note.header.id, engine = runtime.engines.chosen
        // One line while it all fits, else the pickers, then the button or the run, so the run's status and Cancel stay whole.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { pickers(file, running: run != nil); action(file, run: run) }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) { pickers(file, running: run != nil) }
                HStack(spacing: 10) { action(file, run: run) }
            }
        }
        // While a run goes on, where it was sent at the click: a change of Settings since changes nothing of it (ruling 11).
        Group {
            switch runtime.summaries.taken[id] {
            case .onDevice?: Text(S.summaryStaysMac())
            case .server(let taken, _, _, _, let host, let needsKey, _)?:
                Text(!needsKey && isLoopbackHost(host) ? S.summarySendsThisMacMac() : S.summarySendsMac(needsKey ? engineName(taken) : host))
            case nil: Text(engine.onDevice ? S.summaryStaysMac() : engine.onThisMac ? S.summarySendsThisMacMac() : S.summarySendsMac(engineTarget(engine)))
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        // R24: a ready note with no summary whose automatic run waits says what for; for On this Mac while its file is not in place,
        // how far its download is, or Settings' sentence with its button (R30).
        if run == nil, file?.summary == nil, let wait = runtime.auto.wait(id) {
            Text(wait == .call ? S.summaryWaitingCall() : S.summaryWaitingQueue()).font(.caption).foregroundStyle(.secondary)
        } else if run == nil, file?.summary == nil, runtime.auto.waiting.contains(id), engine.id == SummaryEngines.delia,
                  runtime.onThisMac.state == .downloading {
            OnThisMacLine(runtime: runtime).font(.caption).foregroundStyle(.secondary)
        }
        // Ruling 3: Write again replaces the summary shown, and so its ticks.
        if run == nil, let summary = file?.summary, runtime.noteSummary.ticked(summary.text) {
            Text(S.summaryRewriteTicksMac()).font(.caption).foregroundStyle(.secondary)
        }
        if case .waiting(let state)? = run?.phase, local(id) {
            // R30: On this Mac's file not in place and no download running: its Download or Download anyway.
            if state == .downloading { OnThisMacLine(runtime: runtime, sentence: false) }
        } else if case .waiting(let state)? = run?.phase {
            // Ruling 9: the run waits for Apple Intelligence, with the card of its state now; Cancel is beside "Writing…".
            card(state == .off ? S.summaryAppleOff() : S.summaryAppleDownloading(), icon: "hourglass", button: state == .off ? appleButton : nil)
        } else if run == nil, let problem = runtime.summaries.problems[id] {
            let writer = runtime.summaries.writers[id] ?? RunWriter(engine: engine.id, onThisMac: engine.onThisMac)
            let words = problemCard(problem, engine: writer.engine, onThisMac: writer.onThisMac)
            card(words.text, icon: "exclamationmark.circle", button: words.button.map { button in
                (button.label, {
                    if button.fix == .appleSettings { appleButton.action() }
                    else { runtime.ui.openSettings(.summaries, using: openSettings) }
                })
            })
        }
    }
    /// The template and the language, each a pop-up, neither changed while a run goes on.
    @ViewBuilder private func pickers(_ file: SummaryFile?, running: Bool) -> some View {
        let id = note.header.id, (offered, language) = languages
        Picker(S.summaryTemplate(), selection: templateChoice(file)) {
            ForEach(runtime.templates.all, id: \.id) { Text($0.name).tag($0.id) }
        }
        .fixedSize()
        .disabled(running)
        // R2: the language the summary and the follow-ups are written in, the call's own until the user chooses one.
        Picker(S.summaryLanguage(), selection: Binding(get: { language }, set: { runtime.ui.pickedLanguages[id] = $0 })) {
            Text(S.summaryLanguageCall()).tag(String?.none)
            ForEach(offered, id: \.self) { Text(languageName($0)).tag(String?($0)) }
        }
        .fixedSize()
        .disabled(running)
    }
    /// Write summary, or the run with its status and Cancel.
    @ViewBuilder private func action(_ file: SummaryFile?, run: (job: SummaryJob, phase: RunPhase)?) -> some View {
        let id = note.header.id
        if let run {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Group {
                switch run.phase {
                case .writing(let part, let count): Text(count > 1 ? S.summaryWritingPart(String(part), String(count)) : S.summaryWriting())
                case .waiting(let state) where local(id): Text(localWaiting(state)) // R28, R30: the call, or how far its file is
                case .waiting: Text(S.summaryWaitingMac()) // what Cancel stops, with the card of why under it
                }
            }
            .focusable().focused($focusedAction, equals: "running")
            .accessibilityFocused($spokenAction, equals: "running")
            Button(S.summaryCancel()) { runtime.summaries.cancel(id) }
        } else {
            Button(file?.summary == nil ? S.summaryWriteMac() : S.summaryRewrite()) {
                runtime.summaries.write(id, template: template(file), language: languages.chosen)
            }
                .buttonStyle(.borderedProminent)
        }
    }
    /// Whether note `id`'s run writes on this Mac with On this Mac.
    private func local(_ id: String) -> Bool { runtime.summaries.taken[id]?.saved.preset == SummaryEngines.delia }
    /// R28, R30: what a run On this Mac waits for says: the call's end, how far its file's download is, or Settings' sentence.
    private func localWaiting(_ state: TextModelState) -> String {
        if state == .call { return S.summaryLocalCallWaitMac() }
        return runtime.onThisMac.percent.map { S.summaryLocalPreparingMac(String($0)) } ?? onThisMacSentence(runtime.onThisMac)
    }
    private var appleButton: (label: String, action: () -> Void) {
        (S.summaryAppleOpenSettings(), { if let url = URL(string: runtime.engines.appleSettingsURL) { runtime.noteSummary.openLink(url) } })
    }
    private func card(_ text: String, icon: String, button: (label: String, action: () -> Void)?) -> some View {
        noteCard(runtime, scheme: scheme, strong: strong, text, icon: icon, button: button)
    }

    /// The summary, the follow-ups' buttons, and their answers, each with Copy: one lazy stack of rows, so an answer of any
    /// length builds only the rows in view.
    private func answers(_ file: SummaryFile, running: Bool, proxy: ScrollViewProxy) -> some View {
        let id = note.header.id, kinds = runtime.engines.config.prompt.followUps.map(\.id)
        // R23: Suggest speaker names, while a speaker other than Me still has the name Delia gave it; the transcript's speakers,
        // as a rename there changes them.
        let model = runtime.transcription.transcript, speakers = model.noteID == id ? model.speakers : note.body.speakers
        let suggest = runtime.engines.config.prompt.speakers.flatMap { kind in speakerLabels(speakers).contains(where: \.unnamed) ? kind.id : nil }
        return LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            if let summary = file.summary {
                Color.clear.frame(height: 12)
                answer(summary, slot: .summary, key: "summary")
                // R15: each follow-up takes the summary with it. The buttons wrap to a second line in a narrow column.
                Wrap(spacing: 8) {
                    ForEach(kinds, id: \.self) { kind in
                        Button(followUpAction(kind)) {
                            if runtime.summaries.followUp(id, kind, language: languages.chosen) == nil, let run = runtime.summaries.tokens[id] {
                                runtime.noteSummary.revealing[id] = PendingReveal(kind: kind, run: run)
                            }
                        }
                        .disabled(running)
                        .focused($focusedAction, equals: kind)
                        .accessibilityFocused($spokenAction, equals: kind)
                    }
                    // R2: the transcript's language alone, as the names are the call's.
                    if let suggest { Button(S.summarySpeakers()) { runtime.summaries.followUp(id, suggest) }.disabled(running) }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
                .id(Anchor.controls)
                .task(id: returning) {
                    guard let target = returning, target.note == id else { return }
                    await Task.yield()
                    guard !Task.isCancelled, returning == target else { return }
                    // While writing the actions are disabled. Focus the status, which cannot cancel a run.
                    let key = runtime.summaries.running[id] == nil ? target.kind : "running"
                    focusedAction = key
                    spokenAction = key
                    returning = nil
                }
                // R23: a saved answer says whether its names are beside the speakers; it is never one of the answers below.
                if let suggest, file.followUps[suggest] != nil {
                    Text(suggestedSpeakerNames(runtime, id, speakers).isEmpty ? S.summarySpeakersNone() : S.summarySpeakersShown())
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.bottom, 12)
                }
            }
            ForEach(kinds, id: \.self) { kind in
                if let saved = file.followUps[kind] {
                    Section {
                        answer(saved, slot: .followUp(kind), key: kind)
                    } header: {
                        replyHeading(kind, controls: file.summary == nil ? nil : proxy)
                    }
                }
            }
        }
    }
    /// The heading stays in reach all the way to Copy, even when an answer fills several screens.
    private func replyHeading(_ key: String, controls: ScrollViewProxy?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Text(followUpName(key)).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                if let controls {
                    Spacer()
                    let label = S.summaryReturnControls(followUpAction(key))
                    Button(label, systemImage: "chevron.up") {
                        returning = ReturnTarget(note: note.header.id, kind: key)
                        controls.scrollTo(Anchor.controls, anchor: .center)
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(label)
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 4)
        .background(hexColor(runtime.mascot.colours.mode(scheme).surface))
        .id(key)
    }
    /// One answer in the answers' card: its rows, Copy, and for the email Open in mail app; a refused tick under
    /// it. What Copy and Open in mail app said holds for the text they took, and goes once the answer is written again or
    /// ticked.
    @ViewBuilder private func answer(_ saved: SummaryAnswer, slot: SummarySlot, key: String) -> some View {
        let id = note.header.id, summaries = runtime.summaries, work = runtime.settingsWork
        ForEach(runtime.noteSummary.rows(saved.text)) { row in
            AnswerRowView(row: row, tick: { task, checked in
                refusals[key] = nil
                // Quit waits for a tick as for any other change asked for (recording R28).
                work.run {
                    if let problem = await summaries.tick(id, slot: slot, createdMs: saved.createdMs, task: task, checked: checked) {
                        refusals[key] = problem.words(runtime.engines.chosen.id).text
                    }
                }
            }, time: time)
            .padding(.vertical, 3).padding(.horizontal, 12)
        }
        VStack(alignment: .leading, spacing: 8) {
            if let refusal = refusals[key] { Text(refusal).font(.caption).fixedSize(horizontal: false, vertical: true) }
            HStack {
                let done = copied?.key == key && copied?.text == saved.text
                Button(done ? S.summaryCopied() : S.summaryCopy()) {
                    copyOnPage(saved.text, runtime: runtime); copied = (key, saved.text)
                    AccessibilityNotification.Announcement(S.summaryCopied()).post()
                }
                // VoiceOver hears what each Copy takes, and that it took it.
                .accessibilityLabel(copyLabel(key)).accessibilityValue(done ? S.summaryCopied() : "")
                if key == "email" { Button(S.summaryOpenMailMac()) { mail(id, saved.text) } }
            }
            if key == "email", mailLong == saved.text { Text(S.summaryOpenMailLongMac()).font(.caption).fixedSize(horizontal: false, vertical: true) }
            if key == "email", mailUnsaved == saved.text { Text(S.peopleUnsavedMac()).font(.caption).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.top, 8).padding(.bottom, 12).padding(.horizontal, 12)
    }
    /// R21: the email of note `id`, as the click took it, as a draft in the mail app, addressed to the call's people who are
    /// addresses, read as saved once the changes queued are saved, never as the page shows them now; nothing opens when the
    /// last change failed. A text too long for a mail link goes on the pasteboard whole, and the page says so, while it is
    /// still the copy's turn (note R27): a newer Copy ends it, and a More copy still waiting ends at this click. Only a
    /// `mailto:` link within the limit is opened.
    private func mail(_ id: String, _ text: String) {
        let limits = runtime.engines.config.mailto, people = runtime.people, store = runtime.recording.store, summary = runtime.noteSummary
        let current = runtime.library.copyTurn()
        Task {
            guard await people.settle(id) else { mailUnsaved = text; return }
            let saved = if case .file(let file)? = try? await store.meeting(id, limits: people.limits) { file.attendees } else { [String]() }
            let draft = mailDraft(text, people: saved, subjectLabels: limits.subjectLabels, maxChars: limits.maxChars)
            mailUnsaved = nil; mailLong = draft.cut && current() ? text : nil
            if mailLong != nil { summary.copy(text) }
            guard draft.url.hasPrefix("mailto:"), draft.url.utf8.count <= limits.maxChars, let url = URL(string: draft.url) else { return }
            summary.openLink(url)
        }
    }

    /// R15: where the follow-up asked for on this page is: see `PendingReveal.step`. It reads the run and the file itself, as
    /// the scroll's content is worked out again on its own when `revealing` changes, with what the page drew last.
    private var revealTarget: PendingReveal.Target? {
        let id = note.header.id, file: SummaryFile? = if case .file(let file)? = runtime.noteSummary.file(id) { file } else { nil }
        return runtime.noteSummary.revealing[id]?.target(note: id, file: file, running: runtime.summaries.running[id] != nil, written: runtime.summaries.written[id])
    }
    /// R2: the languages the row offers, and the one it shows and its runs take: the user's choice while the engine chosen
    /// offers it, else none, the call's own.
    private var languages: (offered: [String], chosen: String?) {
        let engines = runtime.engines
        let offered = offeredLanguages(named: engines.config.title.languages, writes: engines.onDevice(engines.chosen.id)?.languages)
        return (offered, shownLanguage(picked: runtime.ui.pickedLanguages[note.header.id], offered: offered))
    }
    /// The template picker's selection: what it shows, and the user's choice, kept with the saved summary's time.
    private func templateChoice(_ file: SummaryFile?) -> Binding<String> {
        Binding(get: { template(file) }, set: { picked = PickedTemplate(id: $0, at: file?.summary?.createdMs) })
    }
    /// R16, R20, collections R4: the user's choice while it is listed and no newer summary was saved since, else the start.
    private func template(_ file: SummaryFile?) -> String {
        let templates = runtime.templates
        return shownTemplate(picked: picked, saved: file?.summary?.createdMs, listed: templates.all.map(\.id),
                             start: templates.start(saved: file?.summary?.template, collection: runtime.collections.of(note.header.id)?.template))
    }
    /// R22: a time shows its line in the transcript; nil while the note has no line to show.
    private var time: ((Int64) -> Void)? {
        let id = note.header.id, lines = lines, runtime = runtime
        return lines.isEmpty ? nil : { ms in if let line = lineForTime(ms, shown: lines) { showLine(line, of: id, shown: lines, runtime: runtime) } }
    }
    /// Ask R6: Ask about this call, folded under the summary and its follow-ups until clicked, for a ready call that is no draft;
    /// open, it gives Summary the larger side of the column (`summaryNeedsRoom`), and another note shows it folded again.
    @ViewBuilder private func askRow(under answers: Bool, scroll: ScrollViewProxy? = nil) -> some View {
        let id = note.header.id
        if note.header.status == .ready, !note.header.isDraft {
            let open = runtime.library.askOpen == id
            VStack(alignment: .leading, spacing: 10) {
                if answers { Divider() } // apart from the answers above it
                Unfold(title: S.askCallHeading(), open: open) { runtime.library.askOpen = open ? nil : id }
                if open { AskView(runtime: runtime, scope: .call(id), time: time, scroll: scroll) }
            }
            .padding(roomy ? 12 : 0)
        }
    }
    private var lines: [NoteLine] { shownLines(note, runtime: runtime) }
}

/// R22: the transcript's lines of `note` as it shows them: a line of filler words alone is left out while they are hidden.
@MainActor func shownLines(_ note: StoredNote, runtime: AppRuntime) -> [NoteLine] {
    if runtime.transcription.transcript.noteID == note.header.id { return runtime.transcriptDisplay.lines }
    guard runtime.appSettings.value.hideFillers else { return note.body.lines }
    return note.body.lines.filter { !onlyFillers($0.text, fillers: runtime.fillerWords) }
}

/// One sentence and at most one button, on the note's surface: why a run or a question wrote nothing. `identifier` marks a
/// sentence that holds the user's own words, as a call's title, `external.`.
@MainActor func noteCard(_ runtime: AppRuntime, scheme: ColorScheme, strong: Bool, _ text: String, icon: String,
                         button: (label: String, action: () -> Void)?, identifier: String = "") -> some View {
    let mode = runtime.mascot.colours.mode(scheme)
    return HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(hexColor(mode.recording)).accessibilityHidden(true)
        Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier(identifier)
        if let button { Button(button.label, action: button.action) }
    }
    .padding(12)
    .background(hexColor(mode.surface), in: RoundedRectangle(cornerRadius: 10))
    .overlay { RoundedRectangle(cornerRadius: 10).stroke(strong ? hexColor(mode.text) : .secondary.opacity(0.25)) }
    .accessibilityElement(children: .contain)
}

/// R2: the codes of the languages the summary row offers, in its order: of English, Russian and Spanish, those `named`
/// (`title.languages`) names and, with Apple's model, it writes (`writes`, nil for an engine that writes any).
func offeredLanguages(named: [String: String], writes: Set<String>?) -> [String] {
    ["en", "ru", "es"].filter { named[$0] != nil && writes?.contains($0) != false }
}
/// R2: the language the row shows and a run takes: the one `picked` while the row offers it, else none, the call's own.
func shownLanguage(picked: String?, offered: [String]) -> String? { picked.flatMap { offered.contains($0) ? $0 : nil } }
/// R2: a language the row offers, named in its own language.
private func languageName(_ code: String) -> String {
    switch code {
    case "ru": S.settingsLanguageRussian()
    case "es": S.settingsLanguageSpanish()
    default: S.settingsLanguageEnglish()
    }
}

/// R16: the template the user chose, with the saved summary's time when they chose it.
struct PickedTemplate: Equatable { let id: String; let at: Int64? }

/// A follow-up asked for on the page: its kind, and the run the click started.
struct PendingReveal: Equatable {
    enum Step: Equatable { case wait, reveal, drop }
    let kind: String, run: UUID
    struct Target: Equatable {
        let note: String, request: PendingReveal, step: Step
    }
    func target(note: String, file: SummaryFile?, running: Bool, written: WrittenAnswer?) -> Target? {
        let next = step(file: file, running: running, written: written)
        return next == .wait ? nil : Target(note: note, request: self, step: next)
    }
    /// `reveal` once the file read holds the answer that run saved (`written`, the note's last run's); `drop` once the run
    /// ended and saved none, as after a failure or a Cancel; else `wait`, also while an earlier run's save or a tick's is read.
    func step(file: SummaryFile?, running: Bool, written: WrittenAnswer?) -> Step {
        if let written, written.run == run { return file?.followUps[kind]?.createdMs == written.createdMs ? .reveal : .wait }
        return running ? .wait : .drop
    }
}

/// R16, R20, collections R4: the template the picker shows: the one the user `picked` while it is `listed` and the saved
/// summary is still the one shown when it was picked (`saved`, its time), else where the picker starts.
func shownTemplate(picked: PickedTemplate?, saved: Int64?, listed: [String], start: String) -> String {
    guard let picked, picked.at == saved, listed.contains(picked.id) else { return start }
    return picked.id
}

/// A problem's card: its one sentence, naming `engine`, the id of who was asked, and its one button when it has a fix: Apple
/// Intelligence's settings, another engine chosen in Settings when Apple Intelligence can't write it or the call is too long
/// for the engine, else Settings.
func problemCard(_ problem: SummaryProblem, engine: String, onThisMac: Bool = false) -> (text: String, button: (label: String, fix: SummaryFix)?) {
    let words = problem.words(engine, onThisMac: onThisMac)
    guard let fix = words.fix else { return (words.text, nil) }
    switch (fix, problem) {
    case (.appleSettings, _): return (words.text, (S.summaryAppleOpenSettings(), fix))
    case (.settings, .model), (.settings, .request(.tooLong)): return (words.text, (S.summaryChooseWriterMac(), fix))
    case (.settings, _): return (words.text, (S.summaryOpenSettingsMac(), fix))
    }
}

/// A follow-up's name, its answer's heading.
func followUpName(_ id: String) -> String {
    switch id {
    case "actions": S.summaryFollowUpActions()
    case "email": S.summaryFollowUpEmail()
    default: id
    }
}
/// A follow-up's button, which asks for it to be written.
func followUpAction(_ id: String) -> String {
    switch id {
    case "actions": S.summaryFollowUpActionsMac()
    case "email": S.summaryFollowUpEmailMac()
    default: id
    }
}
/// What an answer's Copy takes, for VoiceOver.
func copyLabel(_ key: String) -> String {
    switch key {
    case "summary": S.summaryCopySummaryMac()
    case "actions": S.summaryCopyActions()
    case "email": S.summaryCopyEmail()
    default: S.summaryCopy()
    }
}

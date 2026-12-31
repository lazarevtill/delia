// Spec: docs/specs/ask.md
// Ask about your calls on Home and Ask about this call on a note's page (R3, R6): a field that asks on Return, and Ask, which
// is Cancel while it answers; before any click, the plan's one line, where the question goes and what goes with it, across
// calls each call by its title and start (R7), or why nothing can, with its one button; then the answer, across calls with its
// sources, each opening its call (R8), or else with the calls it was asked with, and Copy, or why there is none in one card. A
// meeting's brief (R5) is the same row with no field, Send in place of Ask and Close. The plan is read again only when
// something it reads changes, and never while the window is closed (Ruling 12).

import AppKit
import DeliaCore
import SwiftUI

/// Ruling 12: what the plan is read again for: the question, the engine and Apple's model's state, the ready calls by id and
/// title, so a rename reads it too, a summary or people saved, a line's words or a speaker's name saved, and for one call its
/// saved My notes; across calls also each ready call's collection's name and the local day, which the ranking reads (R7);
/// never a recording's changes. Nil while the window is closed; a window
/// covered, or a locked screen, still reads it on a change, as nothing runs between changes.
struct AskPlanKey: Equatable {
    let question: String, engine: EngineView, model: TextModelState?, calls: [[String]], summaries: [String: Int], people: [String: Int]
    let edits: [String: Int]
    let notes: String?
    /// A brief's meeting as last read, nil once it is gone, and whether its Send is under way, so the plan is read again once it
    /// ends with no answer, after Cancel or a failure (R5).
    var meeting: CalendarEvent? = nil, sending = false
    /// R7: across calls, the ready calls' collections' names and the local day.
    var collections: [String?] = [], day = ""
}
@MainActor func askPlanKey(_ runtime: AppRuntime, _ scope: AskScope, question: String, model: TextModelState?) -> AskPlanKey? {
    guard runtime.ui.windowOpen else { return nil }
    let calls = runtime.library.calls.map { [$0.id, $0.header.title] }, engine = runtime.engines.chosen
    let saved = runtime.summaries.saved, people = runtime.people.saved, edits = runtime.library.edits
    switch scope {
    case .calls:
        return AskPlanKey(question: question, engine: engine, model: model, calls: calls, summaries: saved, people: people, edits: edits, notes: nil,
                          collections: runtime.library.calls.map { runtime.collections.of($0.id)?.name }, day: localDay(.now))
    case .brief(let event):
        return AskPlanKey(question: question, engine: engine, model: model, calls: calls, summaries: saved, people: people, edits: edits, notes: nil,
                          meeting: runtime.calendar.meeting(event), sending: runtime.ask.asking == scope)
    case .call(let id):
        let note = runtime.library.selected.flatMap { $0.header.id == id ? $0 : nil }
        return AskPlanKey(question: question, engine: engine, model: model, calls: calls.filter { $0[0] == id }, summaries: [id: saved[id] ?? 0],
                          people: [id: people[id] ?? 0], edits: [id: edits[id] ?? 0], notes: note?.body.myNotes)
    }
}

/// R3, R5, R6: the line under the field, before any click: where the question goes and what goes with it, and how many calls
/// stay out; across calls and for a brief the calls follow it, one to a line, by their titles and starts (`askNames`); one call
/// is named as a whole, with that its transcript stays out when it goes by its summary alone.
func askLine(_ plan: AskPlan, scope: AskScope) -> [String] {
    let count = String(plan.ids.count)
    let sends = switch (scope, plan.target) {
    case (.calls, .onThisMac): S.askStaysMac(count)
    case (.calls, .local): S.askOnThisMacMac(count)
    case (.calls, .thisMacServer): S.askSendsThisMacMac(count)
    case (.calls, .named(let name)): S.askSendsChosen(count, name)
    case (.call, .onThisMac): plan.withoutTranscript ? S.askCallStaysNoTranscriptMac() : S.askCallStaysMac()
    case (.call, .local): plan.withoutTranscript ? S.askCallOnThisMacNoTranscriptMac() : S.askCallOnThisMacMac()
    case (.call, .thisMacServer): plan.withoutTranscript ? S.askCallSendsThisMacNoTranscriptMac() : S.askCallSendsThisMacMac()
    case (.call, .named(let name)): plan.withoutTranscript ? S.askCallSendsNoTranscript(name) : S.askCallSends(name)
    case (.brief, .onThisMac): S.briefStaysMac(count)
    case (.brief, .local): S.briefOnThisMacMac(count)
    case (.brief, .thisMacServer): S.briefSendsThisMacMac(count)
    case (.brief, .named(let name)): S.briefSendsMac(count, name)
    }
    return plan.left > 0 ? [sends, S.askLeftMac(String(plan.left))] : [sends]
}

struct AskView: View {
    let runtime: AppRuntime
    let scope: AskScope
    /// R6: an answer's transcript time shows its line, as the summary's times do; nil across calls.
    var time: ((Int64) -> Void)? = nil
    /// R5: a brief's Close; nil for a question.
    var close: (() -> Void)? = nil
    /// R3, R6: jump within the containing page only on a click. A brief has no typed question.
    var scroll: ScrollViewProxy? = nil
    private enum Anchor { case question, answer }
    @FocusState private var editing: Bool
    @AccessibilityFocusState private var reading: Bool
    @State private var question = ""
    /// The state of the model on this Mac chosen, Apple's or On this Mac's, followed only while the view shows.
    @State private var model: TextModelState?
    /// The answer Copy put on the pasteboard last.
    @State private var copied: UUID?
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let ask = runtime.ask, plan = ask.plans[scope], asking = ask.asking == scope, calls = scope == .calls, brief = scope.isBrief
        let placeholder = calls ? S.askPlaceholder() : S.askCallPlaceholder()
        let problem = asking ? nil : ask.problems[scope].map { askWords($0, writer: ask.writers[scope] ?? chosenWriter, brief: brief) }
        // R3, R5, R6: On this Mac not ready asks nothing: its sentence shows in place of the field and Send, unless a question asked
        // before still runs, whose progress and Cancel stay.
        let waits = !asking && runtime.engines.chosen.id == SummaryEngines.delia
            && (plan?.blocked == .model(.downloading) || plan?.blocked == .model(.call))
        VStack(alignment: .leading, spacing: 8) {
            if calls { Text(S.askHeading()).font(.headline).accessibilityAddTraits(.isHeader) }
            if !waits { HStack(spacing: 10) {
                if !brief {
                    TextField(placeholder, text: $question).textFieldStyle(.roundedBorder).accessibilityLabel(placeholder)
                        .focused($editing).id(Anchor.question)
                        .onSubmit { _ = askClick(runtime, scope, question: question, shown: plan) }.disabled(asking)
                }
                if asking {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(S.askAsking()).foregroundStyle(.secondary)
                    Button(S.summaryCancel()) { ask.cancel() }
                } else {
                    // Held while the plan says nothing can go, and a brief's Send while its plan is read, so a click sends only what the
                    // page named; a question's Ask says the line is still being read.
                    Button(brief ? S.briefSend() : S.askButton()) { _ = askClick(runtime, scope, question: question, shown: plan) }
                        .buttonStyle(.borderedProminent)
                        .disabled(plan?.blocked != nil || brief && plan == nil)
                }
                if let close { Button(S.briefClose(), action: close) }
            } } else if let close { Button(S.briefClose(), action: close) }
            if !asking, let scroll, ask.answers[scope]?.question != nil {
                Button(S.askShowAnswer()) {
                    editing = false
                    scroll.scrollTo(Anchor.answer, anchor: .top)
                    reading = true
                }.buttonStyle(.link)
            }
            if let plan, !asking { line(plan, shown: problem?.text) }
            if let problem { noteCard(runtime, scheme: scheme, strong: contrast == .increased, problem.text, icon: "exclamationmark.circle", button: button(problem.fix),
                                   identifier: ask.problems[scope]?.title == nil ? "" : "external.ask-title") }
            if let answer = ask.answers[scope] {
                let sources = answerSources(answer)
                if let asked = answer.question {
                    Text(asked).font(.headline).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("external.ask-question")
                        .accessibilityFocused($reading).id(Anchor.answer)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(answer.rows) { AnswerRowView(row: $0, tick: nil, time: time, source: sources).padding(.vertical, 3) }
                }
                // R8: an answer that shows its sources needs no list of the calls it was asked with.
                if !answer.cites {
                    Text(S.askFrom(answer.titles.joined(separator: ", "))).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("external.ask-from")
                }
                let done = copied == answer.id
                HStack(spacing: 12) {
                    Button(done ? S.askCopied() : S.askCopy()) {
                        copyOnPage(answer.text, runtime: runtime); copied = answer.id
                        AccessibilityNotification.Announcement(S.askCopied()).post()
                    }
                    .accessibilityValue(done ? S.askCopied() : "")
                    if !asking, !waits, let scroll, answer.question != nil {
                        Button(S.askReturnQuestion()) {
                            scroll.scrollTo(Anchor.question, anchor: .center)
                            editing = true
                        }.buttonStyle(.link)
                    }
                }
            }
        }
        .task(id: askPlanKey(runtime, scope, question: question, model: model)) { await read() }
        .task(id: [String(runtime.ui.windowOpen), runtime.engines.chosen.id]) {
            guard runtime.ui.windowOpen, let local = runtime.engines.onDevice(runtime.engines.chosen.id) else { model = nil; return }
            for await state in local.states { model = state }
        }
        .onDisappear { runtime.ask.leave(scope) }
        .onChange(of: asking) { if $1 { AccessibilityNotification.Announcement(S.askAsking()).post() } }
        // A Cancel can restore the controls for an earlier answer. Only a new reply merits an announcement.
        .onChange(of: ask.answers[scope]?.id) { if $1 != nil { AccessibilityNotification.Announcement(S.askAnswered()).post() } }
        // Search R3: Ask about this in the sidebar fills Home's question; nothing is sent until Ask is clicked.
        .onChange(of: runtime.ui.askFill, initial: true) { if scope == .calls, let words = $1 { question = words; runtime.ui.askFill = nil } }
    }

    /// Before any click, where the question goes and how many calls go with it, and how many stay out; or why nothing can go,
    /// with its one button, unless the card under it says the same.
    @ViewBuilder private func line(_ plan: AskPlan, shown: String?) -> some View {
        if plan.blocked == .model(.downloading), runtime.engines.chosen.id == SummaryEngines.delia {
            OnThisMacLine(runtime: runtime).font(.caption).foregroundStyle(.secondary) // R30: Settings' sentence with its button
                .frame(maxWidth: .infinity, alignment: .leading) // the field's width, which it takes the place of
        } else if let block = plan.blocked {
            let words = askBlockWords(block, scope: scope, engine: runtime.engines.chosen)
            if words.text != shown {
                HStack(spacing: 10) {
                    Text(words.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier(block.title == nil ? "" : "external.ask-title") // a call's title is not Delia's words
                    if let button = button(words.fix) { Button(button.label, action: button.action) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            let sentences = askLine(plan, scope: scope)
            VStack(alignment: .leading, spacing: 2) {
                Text(sentences[0])
                // The calls' titles are the user's words, not Delia's.
                if scope == .calls || scope.isBrief { Text(askNames(plan)).accessibilityIdentifier("external.ask-calls") }
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(sentences.dropFirst(), id: \.self) { Text($0) }
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// R8: an answer's sources, each named by its call and time and opening that call; nil for an answer that shows none.
    private func answerSources(_ answer: AskAnswer) -> AnswerSources? {
        guard answer.cites else { return nil }
        let runtime = runtime
        return AnswerSources(name: { askSourceName($0, title: answer.titles[$0.call - 1], start: answer.starts[$0.call - 1]) },
                             open: { source in
                                 let id = answer.ids[source.call - 1]
                                 Task { await openSource(id, at: source.ms, runtime: runtime) }
                             })
    }

    /// A sentence's one button: Apple Intelligence's settings, or Settings, which holds Summaries.
    private func button(_ fix: SummaryFix?) -> (label: String, action: () -> Void)? {
        switch fix {
        case .appleSettings?:
            (S.summaryAppleOpenSettings(), { if let url = URL(string: runtime.engines.appleSettingsURL) { runtime.noteSummary.openLink(url) } })
        case .settings?: (S.summaryOpenSettingsMac(), { runtime.ui.openSettings(.summaries, using: openSettings) })
        case nil: nil
        }
    }
    private var chosenWriter: RunWriter { RunWriter(engine: runtime.engines.chosen.id, onThisMac: runtime.engines.chosen.onThisMac) }

    /// Ruling 12: `planDelayMs` after the last change, once for changes close together; the line is empty meanwhile, and Ask says
    /// so.
    private func read() async {
        // The window closed: nothing is read, and the plan goes, as nothing of a page nobody sees stays.
        guard askPlanKey(runtime, scope, question: question, model: model) != nil else { runtime.ask.plans[scope] = nil; return }
        // R5: once Send was clicked, the brief keeps the plan it named.
        if scope.isBrief, runtime.ask.asking == scope || runtime.ask.answers[scope] != nil { return }
        runtime.ask.plans[scope] = nil
        do { try await Task.sleep(for: .milliseconds(runtime.ask.config.planDelayMs)) } catch { return }
        let plan = await runtime.ask.plan(scope, question: question)
        guard !Task.isCancelled else { return }
        runtime.ask.plans[scope] = plan
        if runtime.ask.problems[scope] == .planning { runtime.ask.problems[scope] = nil } // the line it waited for is read
    }
}

/// Ask, or Return in the field, with the question as typed: `shown` is the plan the page rendered them with. A blank question
/// says so; a line still being read sends nothing and says so, also when a plan was published since; an empty field then says
/// nothing.
@MainActor @discardableResult func askClick(_ runtime: AppRuntime, _ scope: AskScope, question: String, shown: AskPlan?) -> Task<Void, Never>? {
    let ask = runtime.ask
    guard ask.asking != scope else { return nil }
    let blank = !scope.isBrief && whiteSpaceTrimmed(question).isEmpty
    guard let plan = shown else { if !scope.isBrief && !blank { ask.problems[scope] = .planning }; return nil }
    guard plan.blocked == nil || blank else { return nil }
    return Task { await ask.send(scope, question: question, named: plan) }
}

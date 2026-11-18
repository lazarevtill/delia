// Spec: docs/specs/summary.md
// Settings' Templates (R19, R20): the default template; the three built in; the user's own, each with Edit and Delete, which
// asks first; and Add template, a name and instructions. A refused change keeps what was typed and says why.

import DeliaCore
import SwiftUI

struct TemplatesSection: View {
    let runtime: AppRuntime
    /// The form: open for a new template (`id` nil) or one of the user's; closed when nil.
    @State private var form: (id: String?, name: String, instructions: String)?
    /// The template whose Delete waits for its question's answer.
    @State private var deleting: String?
    @State private var saving = false
    /// R20: the Default template pop-up's selection: the default, saved before it is taken, in turn with Settings' other
    /// changes, so Quit waits for it.
    var defaultTemplateChoice: Binding<String> {
        let templates = runtime.templates, work = runtime.settingsWork
        return Binding(get: { templates.chosenDefault }, set: { id in work.run { await templates.chooseDefault(id) } })
    }
    var body: some View {
        let templates = runtime.templates
        Section(S.summaryTemplatesHeading()) {
            switch templates.read {
            case .newer?: Text(S.summaryErrorTemplatesNewer()).font(.caption).fixedSize(horizontal: false, vertical: true)
            case .templates?:
                Picker(S.summaryTemplatesDefault(), selection: defaultTemplateChoice) {
                    ForEach(templates.all, id: \.id) { Text($0.name).tag($0.id) }
                }
                ForEach(templates.all.prefix(templates.all.count - templates.mine.count), id: \.id) { builtIn in
                    LabeledContent(builtIn.name) { Text(S.summaryTemplatesBuiltIn()).foregroundStyle(.secondary) }
                }
                ForEach(templates.mine, id: \.id) { row($0) }
                if templates.mine.isEmpty { Text(S.summaryTemplatesNone()).foregroundStyle(.secondary) }
                if form != nil { editor() } else {
                    Button(S.summaryTemplatesAdd()) { form = (nil, "", ""); deleting = nil }
                }
            case nil: if templates.unreadable { Text(S.summaryTemplatesUnreadableMac()).font(.caption).fixedSize(horizontal: false, vertical: true) }
            }
            // A file that cannot be read says so once, above.
            if let message = templates.message, !templates.unreadable {
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(saving)
    }

    /// One of the user's templates: Edit and Delete, or the question Delete asks first.
    @ViewBuilder private func row(_ template: UserTemplate) -> some View {
        if deleting == template.id {
            VStack(alignment: .leading, spacing: 6) {
                Text(S.summaryTemplatesDeleteConfirmMac(template.name)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(S.summaryTemplatesDelete(), role: .destructive) {
                        let id = template.id
                        run(runtime.templates.change(.delete(id: id))) { deleting = nil; if form?.id == id { form = nil } }
                    }
                    Button(S.summaryTemplatesCancel()) { deleting = nil }
                }
            }
        } else {
            HStack {
                Text(template.name)
                Spacer()
                Button(S.summaryTemplatesEdit()) { form = (template.id, template.name, template.instructions); deleting = nil }
                Button(S.summaryTemplatesDelete()) { deleting = template.id }
            }
        }
    }
    /// The form: the name, the instructions with their hint, Save and Cancel.
    @ViewBuilder private func editor() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(S.summaryTemplatesName(), text: Binding(get: { form?.name ?? "" }, set: { form?.name = $0 }))
                .textFieldStyle(.roundedBorder)
            TextField(S.summaryTemplatesInstructions(), text: Binding(get: { form?.instructions ?? "" }, set: { form?.instructions = $0 }), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(3...8)
            Text(S.summaryTemplatesHint()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(S.summaryTemplatesSave()) {
                    guard let typed = form else { return } // as typed at the click
                    let change: TemplateChange = typed.id.map { .edit(id: $0, name: typed.name, instructions: typed.instructions) }
                        ?? .add(name: typed.name, instructions: typed.instructions)
                    // What was typed stays when the change is refused, so it can be corrected.
                    run(runtime.templates.change(change)) { form = nil }
                }
                Button(S.summaryTemplatesCancel()) { form = nil }
            }
        }
    }
    /// While a change is saved the section waits for it; `then` runs once it was saved.
    private func run(_ change: Task<Bool, Never>, then: @escaping () -> Void) {
        saving = true
        Task { if await change.value { then() }; saving = false }
    }
}

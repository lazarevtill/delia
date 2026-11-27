// Settings' Collections (docs/specs/collections.md R1, R2, R4, R6): each collection's name with Rename and Delete collection,
// which asks first, the summary template its notes start at, and its rules with Add rule, which offers a title's rule and a
// person's, Remove rule and Save rules; and Add collection.

import DeliaCore
import SwiftUI

struct CollectionsSection: View {
    let collections: NoteCollections
    let templates: NoteTemplates
    /// The name typed for a new collection.
    @State private var name = ""
    var body: some View {
        Section(S.settingsCollections()) {
            Text(S.settingsCollectionsMacDetail()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            switch collections.read {
            case .newer?: Text(S.collectionsErrorNewer()).font(.caption)
            case .collections?:
                if collections.list.isEmpty { Text(S.settingsCollectionsNone()).foregroundStyle(.secondary) }
                ForEach(collections.list) { CollectionEditor(collections: collections, templates: templates, saved: $0) }
                HStack {
                    TextField(S.settingsCollectionsName(), text: $name, prompt: Text(S.settingsCollectionsName()))
                        .textFieldStyle(.roundedBorder).labelsHidden().onSubmit(add)
                    Button(S.settingsCollectionsAdd(), action: add).fixedSize()
                }
            case nil: if collections.unreadable { Text(S.collectionsUnreadable()).font(.caption) }
            }
            // A file that cannot be read says so once, above.
            if let message = collections.message, !collections.unreadable {
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    /// The name typed goes once the collection is added, unless another was typed meanwhile.
    private func add() {
        let typed = name, adding = collections.change(.add(name: typed))
        Task { if await adding.value, name == typed { name = "" } }
    }
}

/// One collection: its name and its rules as typed until they are saved, else as saved, through every read; while Save rules
/// runs, the rules it took cannot change (R1, R5).
private struct CollectionEditor: View {
    let collections: NoteCollections
    let templates: NoteTemplates
    let saved: NoteCollection
    @State private var name: String?
    @State private var rules: [CollectionRule]?
    @State private var saving = false
    var body: some View {
        let shown = rules ?? saved.rules
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(S.settingsCollectionsName(), text: Binding(get: { name ?? saved.name }, set: { name = $0 }))
                    .textFieldStyle(.roundedBorder).labelsHidden().onSubmit(rename)
                Button(S.settingsCollectionsRename(), action: rename).disabled((name ?? saved.name) == saved.name).fixedSize()
                Button(S.settingsCollectionsDelete(), systemImage: "trash") { collections.deleteAsked = saved } // R6: asks first
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(S.settingsCollectionsDelete())
            }
            // R4: the template its notes' Summary starts at; one deleted since shows as the default, as a note's picker takes it.
            Picker(S.settingsCollectionsTemplateMac(), selection: Binding(get: { saved.template.flatMap { id in templates.all.contains { $0.id == id } ? id : nil } },
                                                                       set: { collections.change(.template(id: saved.id, template: $0)) })) {
                Text(S.settingsCollectionsTemplateDefault()).tag(String?.none)
                ForEach(templates.all, id: \.id) { Text($0.name).tag(Optional($0.id)) }
            }
            Text(S.settingsCollectionsRules()).font(.caption).foregroundStyle(.secondary)
            ForEach(shown.indices, id: \.self) { index in
                let kind = ruleName(shown[index].kind)
                HStack {
                    Text(kind).font(.caption).fixedSize()
                    TextField(kind, text: Binding(get: { (rules ?? saved.rules).indices.contains(index) ? (rules ?? saved.rules)[index].text : "" },
                                                  set: { text in edit { if $0.indices.contains(index) { $0[index].text = text } } }))
                        .textFieldStyle(.roundedBorder).labelsHidden()
                    Button(S.settingsCollectionsRuleRemove(), systemImage: "minus.circle") { edit { if $0.indices.contains(index) { $0.remove(at: index) } } }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help(S.settingsCollectionsRuleRemove())
                }
            }
            HStack {
                Menu(S.settingsCollectionsRuleAdd()) {
                    ForEach(ruleKinds, id: \.self) { kind in Button(ruleName(kind)) { edit { $0.append(CollectionRule(kind: kind, text: "")) } } }
                }
                .fixedSize()
                Spacer()
                Button(S.settingsCollectionsRulesSave(), action: save).disabled(rules == nil || rules == saved.rules)
            }
        }
        .disabled(saving)
    }
    private func edit(_ change: (inout [CollectionRule]) -> Void) { var typed = rules ?? saved.rules; change(&typed); rules = typed }
    private func rename() {
        let typed = name ?? saved.name, renaming = collections.change(.rename(id: saved.id, name: typed))
        Task { if await renaming.value, name == typed { name = nil } }
    }
    private func save() {
        let typed = rules ?? saved.rules, saving = collections.change(.rules(id: saved.id, rules: typed))
        self.saving = true
        Task { if await saving.value, rules == typed { rules = nil }; self.saving = false }
    }
}

/// R2: the kinds of rule Add rule offers, in its order.
let ruleKinds = ["title", "person"]
/// A rule's kind as Settings names it.
func ruleName(_ kind: String) -> String { kind == "person" ? S.settingsCollectionsRulePerson() : S.settingsCollectionsRuleTitle() }

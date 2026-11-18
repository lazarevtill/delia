// Settings' Collections (docs/specs/collections.md R1, R2): each collection's name with Rename and Delete collection, and its
// rules with Add rule, Remove rule and Save rules; and Add collection. The Mac has no people yet, so Add rule adds a Title
// contains rule, and no summary yet, so a collection names no template here.

import DeliaCore
import SwiftUI

struct CollectionsSection: View {
    let collections: NoteCollections
    /// The name typed for a new collection.
    @State private var name = ""
    var body: some View {
        Section(S.settingsCollections()) {
            Text(S.settingsCollectionsMacDetail()).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            switch collections.read {
            case .newer?: Text(S.collectionsErrorNewer()).font(.caption)
            case .collections?:
                if collections.list.isEmpty { Text(S.settingsCollectionsNone()).foregroundStyle(.secondary) }
                ForEach(collections.list) { CollectionEditor(collections: collections, saved: $0) }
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
                Button(S.settingsCollectionsDelete(), systemImage: "trash") { collections.change(.delete(id: saved.id)) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help(S.settingsCollectionsDelete())
            }
            Text(S.settingsCollectionsRules()).font(.caption).foregroundStyle(.secondary)
            ForEach(shown.indices, id: \.self) { index in
                let kind = shown[index].kind == "person" ? S.settingsCollectionsRulePerson() : S.settingsCollectionsRuleTitle()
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
                Button(S.settingsCollectionsRuleAdd()) { edit { $0.append(CollectionRule(kind: "title", text: "")) } }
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

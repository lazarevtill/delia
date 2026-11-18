# Collections

The user's collections of calls, the rules that sort a note into one when it becomes ready, and the summary template a collection names: on Windows the rules in `apps/windows/crates/delia-core/src/collections.rs`, the file in `apps/windows/crates/delia-store/src/collections_file.rs`, the commands and the sorting in `apps/windows/shell/src/collections.rs`, Settings' section in `apps/windows/ui/src/components/CollectionsSettings.svelte`, the note page's choice in `apps/windows/ui/src/components/CollectionPick.svelte`, the Notes list's filter in `apps/windows/ui/src/pages/Notes.svelte` with its state in `apps/windows/ui/src/lib/collections.ts`; on the Mac the rules in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Collections.swift` and the file in `apps/mac/Packages/DeliaKit/Sources/DeliaStore/CollectionsStore.swift`; the limits in `shared/config/collections.json` and the fixtures in `shared/fixtures/collections/`.

## What the user sees

- On Windows, Settings has Collections: each collection with its name, Rename and Delete, the summary template its calls start at, and its rules, each Title contains or Person is (or @domain) with words, Add rule, Remove rule and Save rules; and Add collection.
- A call that becomes ready goes to the first collection, in Settings' order, with a rule it matches. A note's page has Collection, None or one of them, which moves the call; the Notes list has a Collection filter beside the person filter.

## Rules

- **R1** The collections are `collections.json` in the data folder: `{"version": 1, "next", "collections": [{"id", "name", "template", "rules": [{"kind", "text"}]}], "notes": {"<note id>": "<collection id>" | null}}`. Ids are `collection-<k>`, `k` from 1 below `next` with no leading zero, each once; names are not blank, without white space at either end, at most `maxNameChars` characters and different from the others ignoring case; there are at most `maxCollections`; `template` is null or a template id that is not blank; `notes` holds each note sorted or moved, by its id of digits, with its collection, one that is there, or null for none. No file is no collections, `next` 1; a file this version cannot read is renamed to `collections.json.bad` and is none; one a newer version wrote is left as it is, never written over, and Settings says so (`collections.error.newer`). A change is made under one lock, checked, saved whole and then heard by the window as `collections-changed`; a change that fails to save says why (`collections.error.save`). Add takes a name, trimmed, and the id of `next`, which moves on; Rename keeps the id; a name that is blank (`collections.error.name`), too long (`collections.error.name-long`) or taken (`collections.error.name-taken`), an Add past `maxCollections` (`collections.error.full`) and a change to a collection that is not there (`collections.error.missing`) are refused. Delete removes the collection and leaves its notes in none; its id is never given again. Settings shows what is saved, from its newest read, read again when the collections or the templates change: a name or rules typed and not saved stay through a read, and a choice refused shows what is saved again.
- **R2** A collection's rules are kept in the order given, at most `maxRules` (`collections.error.rules`): each `title`, words the call's title holds, or `person`, one of the call's people ([People and the meeting](people.md) R1) whose name or address is the words, or, for words that start with `@`, a person's address whose domain is that domain or one under it. A rule's words are trimmed, not blank and of a kind it knows (`collections.error.rule`) and at most `maxRuleChars` characters (`collections.error.rule-long`).
- **R3** A note a run saves ready, a re-transcription's included ([Recording and transcription](recording.md) R32), that `notes` does not hold yet goes, once, to the first collection in the file's order with a rule its title and people match, comparing as search does, ignoring case and `ё` and `е` ([Search](search.md) R1), or to none; `notes` then holds it, so the rules never move it again. With no collections, or a file this version cannot change, nothing is recorded, and a meeting file that is there but cannot be read, is not valid or was written by a newer version leaves the note unsorted. A note saved ready while the launch still opens the notes is sorted once they are open.
- **R4** A collection may name the summary template its calls start at. A note's template picker starts at its saved summary's template while it is there, else its collection's while it is there, else the default ([Summary and follow-ups](summary.md) R16, R20).
- **R5** While the user has collections, a note's page has Collection (`notes.collection`): None (`notes.collection-none`) or one of them, and a choice moves the note there at once, `notes` holding it, so the rules never move it again; the note moved is the one shown at the choice, and a choice refused shows what is saved again. The page and the list show their newest read of the collections. The Notes list has a Collection filter (`notes.collection`, Any `notes.search-any-collection`) that narrows the list the search and the other filters leave to the collection's notes; a filter whose collection is deleted shows every note again, and Clear ([Search](search.md) R2) clears it with the other filters. While Save rules runs, the rules it took cannot change.

## Settings and defaults

`shared/config/collections.json`:

| Key | Default | Meaning |
|---|---|---|
| `maxCollections` | 50 | The most collections (R1). |
| `maxNameChars` | 80 | The longest name (R1). |
| `maxRules` | 20 | The most rules of a collection (R2). |
| `maxRuleChars` | 120 | The longest words of a rule (R2). |

## Fixtures

`shared/fixtures/collections/`, replayed by the Windows and Mac tests:

- `rules.json` (R3): `{"rules", "cases": [{"name", "collections": [{"id", "rules"}], "title", "people", "expected"}]}`, `expected` the collection's id or null.
- `changes.json` (R1 to R3, R5): `{"rules", "limits", "cases": [{"name", "before", "change": {"kind", …}, "expected": {"after"} | {"error"}}], "files": [{"name", "bytes", "valid"}]}`.

The template a note's picker starts at (R4) is in `shared/fixtures/summary/templates.json`, `starts`, a case's `collection` the template of its note's collection; the Mac replays the cases without a saved summary.

## Code

- Windows: R2's and R3's matching in `sort_into` of `apps/windows/crates/delia-core/src/collections.rs`, tested against `rules.json` in `apps/windows/crates/delia-core/tests/collections_fixtures.rs`; R1's file and changes in `apps/windows/crates/delia-store/src/collections_file.rs`, tested against `changes.json` in `apps/windows/crates/delia-store/tests/collections_file_fixtures.rs`; the commands `collections_get` and `collections_change` and R3's sorting, `became_ready`, which hears `NotesEvent::Ready` of `apps/windows/crates/delia-notes/src/runner.rs`, in `apps/windows/shell/src/collections.rs`; R4's start in `startTemplate` of `apps/windows/ui/src/lib/summary.ts`, read by `apps/windows/ui/src/components/SummaryPanel.svelte`; R5's choice in `apps/windows/ui/src/components/CollectionPick.svelte` and filter in `apps/windows/ui/src/pages/Notes.svelte`, with `apps/windows/ui/src/lib/collections.ts` tested in `apps/windows/ui/tests/collections.test.ts`; Settings' section in `apps/windows/ui/src/components/CollectionsSettings.svelte`.
- Mac: R1's, R2's and R3's rules in `Collections`, `CollectionRule.matches` and `sortInto`, and R4's start in `startTemplate`, of `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Collections.swift`, tested against the fixtures in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/CollectionsTests.swift`; R1's file, its changes and R3's sorting in one turn in `CollectionsStore` of `apps/mac/Packages/DeliaKit/Sources/DeliaStore/CollectionsStore.swift`, tested in `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/CollectionsStoreTests.swift`.

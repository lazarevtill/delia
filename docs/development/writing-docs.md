# Writing docs

Write a current-state page and preserve stable, testable spec rules. Start in `tools/delialib/docs.py` and `tools/delialib/rules.py`.

Lead with the question a reader is trying to answer. State what happens, when it fails, and what leaves the computer before naming source files. Keep rule IDs stable so code and tests can find the exact contract.

Readers start with the [project README](../../README.md) or [Start here](../development/project-tour.md). The generated documentation index is a lookup table, not the onboarding guide. Put long implementation maps after the explanation, rather than in the scope line.

## Where a doc goes

Each folder of `docs/` holds one kind of doc:

- `specs`: current behaviour, one doc per feature, stating which app implements it.
- `architecture`: the overview, modules and dependencies, storage, privacy and network.
- `platforms`: one doc per OS: APIs, permissions, packaging.
- `operations`: build, CI, release, signing, versions, the update channel.
- `development`: setup, the tools, testing, writing docs, strings, porting.
- `brand`: identity, colours, motion and sounds of the mascot, icons and wordmarks.

A doc sits directly inside one of these folders, has the extension `.md` in lower case and is saved as UTF-8 without a BOM. The check reports misplaced lowercase `.md` files under `docs/`; other extensions are ignored.

## The shape of every doc

- `# Title`, then one line saying what the doc covers, with its code paths. That line is the scope line: a plain sentence, and it is the doc's line in `docs/README.md`.
- One topic per file, with a kebab-case file name.
- Current state only. No history and no "previously" or "resolved" narrative; git keeps the history. Superseded text is deleted.
- No written outline or table of contents. The headings are the outline: `python tools/delia.py outline <doc>` prints them, and GitHub shows them.
- A path in backticks must exist, and a relative link must resolve. [The delia.py tool](tools.md) lists every rule of the check.

## The shape of a spec

A spec is one file per feature in the `specs` folder, with these sections:

- What the user sees.
- Rules, numbered `R1` to `Rn`. Each rule is testable, and is an unindented list item `- **R<n>** …` under the heading `## Rules`; a marker goes right after the label: `- **R3** (manual) …` or `- **R3 (retired)** …`.
- Settings and defaults, pointing at the files in `shared/`.
- Failure and privacy behaviour.
- Fixtures.
- Code: the Mac and Windows paths that exist now. State when an app has no implementation.

A new module with a spec names it on its first line as `// Spec: docs/specs/<name>.md`, above a Rust file's `//!` module doc; a file under several specs gives one such line for each, one after another from the first line. This is an authoring rule, not a checked property. Tests name the rules they pin, for example `spec: detection R3`. A rule only a person can check is marked `(manual)`.

## Rule IDs

- Rule numbers are never renumbered and never reused.
- A removed rule stays in place as `R4 (retired)`.
- A new rule takes the next number that was never used.

## Docs change with the code

A behaviour change and its docs land in the same commit. The commit that creates a module also names it in a doc in the `specs` or `architecture` folder; `python tools/delia.py check` fails otherwise.

## No skills

Repo knowledge lives in `docs/` and `tools/`, never in agent skills, so every harness and every person sees the same thing. `CLAUDE.md` only points at `AGENTS.md`.

The checks do not verify factual accuracy, scope-line code paths, prose style, filename style or test semantics. Read the named implementation and its assertions when updating a doc. Keep designs and plans in `plans/`, outside `docs/`; docs state only implemented behaviour.

## Source reference

How a doc is shaped, how a spec numbers its rules and when docs change, with structural checks in `tools/delialib/docs.py` and rule-tag checks in `tools/delialib/rules.py`.

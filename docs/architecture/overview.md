# Architecture overview

The modules of the two apps and which may use which, as far as the code exists: `apps/windows/shell` with `apps/windows/ui`, and `apps/mac/App`.

## Modules

Both apps are split into the same modules with the same jobs; the full list is in [the design](../../plans/delia-design.md), section 6.2. These exist so far:

- `apps/windows/shell`: the Windows `app` module, the Tauri commands. It holds only the generated strings file `apps/windows/shell/src/strings.rs`.
- `apps/windows/ui`: the Svelte front end of the Windows app. It holds only the generated strings file `apps/windows/ui/src/lib/strings.ts`.
- `apps/mac/App`: the Mac `app` module, SwiftUI and AppKit. It holds only the generated strings file `apps/mac/App/Generated/Strings.swift`.

## Dependency rules

- `core` uses nothing.
- `audio`, `speech`, `calendar`, `ai`, `net` and `store` may use `core`, `net` and `store`.
- `notes` may also use `audio`, `speech`, `calendar` and `ai`.
- `app` and the Windows `shell` may use anything; they alone use the UI framework or Tauri.
- Tauri commands only parse input, call a module and return.

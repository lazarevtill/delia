# GLib 0.18.5 security backport

The official `glib` 0.18.5 crate in this directory, with upstream's two-line fix for RUSTSEC-2024-0429 in `src/variant_iter.rs`.

The GTK 0.18 stack constrains GLib to 0.18; adding a second 0.20 or newer GLib does not fix the copy GTK uses. The eligible Tauri 2.12.7 still depends on GTK 0.18 and WebKitGTK 2, as checked against crates.io on 2026-12-03. The workspace therefore patches the existing crate through `[patch.crates-io]`. Its version stays 0.18.5: this is a source backport, not a fabricated upstream release.

Tauri 2.13.0 supplies a supported upgrade path through GTK 0.19 and GLib 0.22, but was published on 2026-11-28 and meets the repository's 14-day rule no earlier than 2026-12-12. The owner's high/critical security exception does not apply: GitHub rates [this advisory](https://github.com/advisories/GHSA-wrw7-89jp-8q8g) Moderate, CVSS 6.9. Prefer that upstream upgrade once eligible and verified on the desktop hosts.

The source is the [official 0.18.5 archive](https://static.crates.io/crates/glib/glib-0.18.5.crate), SHA-256 `233daaf6e83ae6a12a52055f568f9d7cf4671dabb78ff9560ab6da230ce00ee5`, matching the original Cargo lockfile. Every file is retained, including LICENSE, COPYRIGHT, the original Cargo manifest and upstream tests. `shared/config/vendor-glib.json` records the archive, fix, original file hashes and patched file hash. Nothing comes from a replacement package or third-party fork.

The only source change is [upstream commit b5a4071e439bef2b5eea76c3aa25e5ae84839e34](https://github.com/gtk-rs/gtk-rs-core/commit/b5a4071e439bef2b5eea76c3aa25e5ae84839e34), merged in [gtk-rs PR 1343](https://github.com/gtk-rs/gtk-rs-core/pull/1343): declare `p` mutable and pass `&mut p` to `g_variant_get_child`. The C function writes the pointer through that argument. Passing `&p` violated Rust's aliasing rules and allowed optimized code to keep the null value.

`tools/tests/test_glib_patch.py` checks the entire source tree, reconstructs and hashes the original file by reversing exactly those two edits, and rejects a registry GLib or a missing workspace override. It runs in the ordinary shared Python test suite. `python3 apps/linux/scripts/check-glib.py` builds the actual workspace-selected GLib with `--release --locked`, checks that Cargo selected this directory, and links an optimized regression test against that artifact. The test exercises `next`, `next_back`, `nth`, `nth_back`, `last`, mixed traversal, empty arrays and UTF-8 strings without opening a display. The unpatched 0.18.5 failed this test with SIGSEGV on the pinned Rust 1.99.1 toolchain.

Version-only scanners can still report 0.18.5; use the source and resolution evidence to assess this specific backport. No advisory is globally ignored or dismissed by this change. Remove the override and vendored crate only when the entire Tauri/GTK dependency chain resolves to an eligible fixed upstream GLib, and retain the regression test against that selected crate.

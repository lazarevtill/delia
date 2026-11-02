# Dependencies

Every pinned toolchain and dependency, why it is needed and when it was checked against its latest stable upstream release: `apps/windows/rust-toolchain.toml`, `apps/windows/crates/delia-core/Cargo.toml` and `apps/windows/crates/delia-store/Cargo.toml`, locked in `apps/windows/Cargo.lock`.

| Name | Pinned version | Why | Checked |
|---|---|---|---|
| Rust toolchain | 1.99.1 | Builds and tests the Windows crates. Pinned in `apps/windows/rust-toolchain.toml`. | 2026-11-02 |
| serde | =1.0.229 | Dev-dependency of `delia-core`: derives the types its fixture test reads the shared JSON fixtures into. | 2026-11-02 |
| serde_json | =1.0.154 | Dependency of `delia-store`: reads the identifier in `shared/config/app.json` and reads and writes `setup-state.json`. Dev-dependency of `delia-core`: parses the shared JSON fixtures in its fixture test. | 2026-11-02 |
| windows-sys | =0.61.2 | Dependency of `delia-store`: `GetDiskFreeSpaceExW`, the free space on the data folder's volume. | 2026-11-02 |

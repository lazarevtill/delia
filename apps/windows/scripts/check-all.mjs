// Every check of the repository and the Windows app, in the order CI's Windows job runs them: the shared checks, the
// front end, the Rust workspace and a debug build. Run from apps/windows: `node scripts/check-all.mjs`. It stops at the
// first step that fails. Hardware tests and the UI run check stay separate (docs/platforms/windows.md).
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const app = fileURLToPath(new URL("..", import.meta.url));
const repo = fileURLToPath(new URL("../../..", import.meta.url));

const steps = [
  ["docs, strings, rules and fixtures", "python tools/delia.py check", repo],
  ["tool tests", "python -m unittest discover -s tools/tests", repo],
  ["clean install", "npm ci", app],
  ["front-end tests", "npm test", app],
  ["type check", "npx svelte-check", app],
  ["Rust format", "cargo fmt --all --check", app],
  ["Rust lints", "cargo clippy --workspace --all-targets --locked -- -D warnings", app],
  ["Rust tests", "cargo test --workspace --locked", app],
  ["debug build", "npm run tauri build -- --debug --no-bundle", app],
];

// Without it the sherpa-onnx build script downloads its archive itself and checks nothing (docs/operations/build.md).
if (!process.env.SHERPA_ONNX_ARCHIVE_DIR) {
  console.error("SHERPA_ONNX_ARCHIVE_DIR is not set: fetch and check the archive as docs/operations/build.md says.");
  process.exit(1);
}

const done = [];
for (const [name, command, cwd] of steps) {
  console.log(`\n== ${name}: ${command}`);
  const started = Date.now();
  const { status } = spawnSync(command, { cwd, shell: true, stdio: "inherit" });
  done.push(`${status === 0 ? "ok    " : "FAILED"} ${name} (${Math.round((Date.now() - started) / 1000)} s)`);
  if (status !== 0) {
    console.log(`\n${done.join("\n")}`);
    process.exit(status ?? 1);
  }
}
console.log(`\n${done.join("\n")}\nevery check passed`);

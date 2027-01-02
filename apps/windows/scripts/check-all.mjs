// Every check of the repository and the Windows app, in the order CI's Windows job runs them: the shared checks, the
// front end, the Rust workspace and a debug build. Run from apps/windows: `node scripts/check-all.mjs`. It stops at the
// first step that fails, and fails when a crate of the workspace ran no test. Hardware tests and the UI run check stay
// separate (docs/platforms/windows.md).
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { packagesWithoutTests, passedPerTarget } from "./test-counts.mjs";

const app = fileURLToPath(new URL("..", import.meta.url));
const repo = fileURLToPath(new URL("../../..", import.meta.url));

const steps = [
  ["docs, strings, rules and fixtures", "python tools/delia.py check", repo],
  ["tool tests", "python -m unittest discover -s tools/tests", repo],
  ["clean install", "npm ci", app],
  ["front-end and script tests", "npm test", app],
  ["type check", "npx svelte-check", app],
  ["Rust format", "cargo fmt --all --check", app],
  ["Rust lints", "cargo clippy --workspace --all-targets --locked -- -D warnings", app],
  ["Rust tests", "cargo test --workspace --locked", app, everyCrateRanTests],
  ["debug build", "npm run tauri build -- --debug --no-bundle", app],
  ["MCP stream", "python -I ../../tools/check-mcp-stream.py", app],
];

/** Runs `command`, its output shown as it comes; with `keep`, also returns stdout and stderr merged, in order. */
function run(command, cwd, keep) {
  return new Promise((resolve) => {
    const child = spawn(keep ? `${command} 2>&1` : command, {
      cwd,
      shell: true,
      stdio: ["inherit", keep ? "pipe" : "inherit", "inherit"],
    });
    let output = "";
    child.stdout?.on("data", (data) => {
      process.stdout.write(data);
      output += data;
    });
    child.on("close", (status) => resolve({ status, output }));
  });
}

/** The zero-test guard: the names of the crates that passed no test, from the `cargo test` output. */
function everyCrateRanTests(output) {
  const metadata = spawnSync("cargo metadata --no-deps --format-version 1 --locked", {
    cwd: app,
    shell: true,
    encoding: "utf-8",
    maxBuffer: 64 * 1024 * 1024,
  });
  if (metadata.status !== 0) {
    return ["cargo metadata failed"];
  }
  return packagesWithoutTests(JSON.parse(metadata.stdout), passedPerTarget(output)).map(
    (name) => `${name} ran no test`,
  );
}

// Without it the sherpa-onnx build script downloads its archive itself and checks nothing (docs/operations/build.md).
if (!process.env.SHERPA_ONNX_ARCHIVE_DIR) {
  console.error("SHERPA_ONNX_ARCHIVE_DIR is not set: fetch and check the archive as docs/operations/build.md says.");
  process.exit(1);
}
// The shell's build script makes its llama folder from them, on a fresh checkout and in CI (docs/operations/build.md).
for (const name of ["LLAMA_SERVER_ARCHIVE_DIR", "VC_REDIST_DIR"]) {
  if (!process.env[name]) {
    console.error(`${name} is not set: fetch what it names as docs/operations/build.md says.`);
    process.exit(1);
  }
}

const done = [];
for (const [name, command, cwd, guard] of steps) {
  console.log(`\n== ${name}: ${command}`);
  const started = Date.now();
  const { status, output } = await run(command, cwd, guard !== undefined);
  const problems = status === 0 && guard ? guard(output) : [];
  const ok = status === 0 && problems.length === 0;
  done.push(`${ok ? "ok    " : "FAILED"} ${name} (${Math.round((Date.now() - started) / 1000)} s)`);
  if (!ok) {
    console.log(`\n${[...problems, ...done].join("\n")}`);
    process.exit(status || 1);
  }
}
console.log(`\n${done.join("\n")}\nevery check passed`);

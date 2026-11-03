// The tests each crate of the workspace ran, from the output of `cargo test` and `cargo metadata`: a crate whose tests
// were all deleted would otherwise leave the run green (docs/operations/build.md).

/** Passed tests per test target, from the merged stdout and stderr of `cargo test`. */
export function passedPerTarget(output) {
  const passed = new Map();
  let target = null;
  for (const line of output.split(/\r?\n/)) {
    const running = line.match(/^\s*Running (?:unittests )?\S+ \((.+)\)\s*$/);
    const doc = line.match(/^\s*Doc-tests (\S+)\s*$/);
    const result = line.match(/^test result: \w+\. (\d+) passed/);
    if (running) {
      // target\debug\deps\<target>-<hash>.exe
      target = running[1].split(/[\\/]/).pop().replace(/\.exe$/, "").replace(/-[0-9a-f]+$/, "");
    } else if (doc) {
      target = doc[1];
    } else if (result && target !== null) {
      passed.set(target, (passed.get(target) ?? 0) + Number(result[1]));
      target = null;
    }
  }
  return passed;
}

/** The packages of `cargo metadata --no-deps` none of whose targets passed a test. */
export function packagesWithoutTests(metadata, passed) {
  return metadata.packages
    .filter((p) => !p.targets.some((t) => (passed.get(t.name.replaceAll("-", "_")) ?? 0) > 0))
    .map((p) => p.name);
}

# Summaries on this PC: the built-in local engine on Windows

Tasks 1 to 5 are done (#174); the owner checks are open.

**Goal:** a ready note's summary, follow-ups, questions and title are written on the PC itself by default, with nothing sent anywhere, as the Mac does with Apple's on-device model (owner, 2026-11-25: "both engines, local by default"). The user can still choose any other engine in Settings.

**Spec:** `docs/specs/summary.md` grows rules for the `delia` preset ("On this PC"), the language line and the offer; `docs/specs/models.md` for the new file; `docs/architecture/privacy.md` for the loopback engine; `docs/architecture/dependencies.md` and `NOTICE.md` for the bundled program.

## Decisions

- **Program:** llama.cpp's `llama-server` from release v1.0.0, whose binaries are the `b12359` prerelease build `llama-b12359-bin-win-vulkan-x64.zip` (38,090,643 bytes, sha256 `e8d18c6e4210cca87e7307c2ea78363ac8d158e4e1397358ec96ab70b53a0d5e`, MIT). llama.cpp's stable tags carry only `nightly-tag.txt`, naming the `b####` build that holds the binaries. The owner took v1.0.0 before its 14 days (2026-11-27).
- **Model:** Gemma 4 E4B instruction-tuned, Google's QAT q4_0 GGUF (`google/gemma-4-E4B-it-qat-q4_0-gguf`, file `gemma-4-E4B_q4_0-it.gguf`, 5,154,941,280 bytes, Apache-2.0). Chosen over Qwen3-4B in a bake-off on this PC: it writes Russian well, cites times, and writes Spanish in Spanish once the language line follows the instructions; Qwen3-4B wrote a Spanish call in English even then.
- **Measured** (Core Ultra 7 255H, Arc 140T, 32 GB; `-c 32768`; one request per call):

  | | 40 min, English | 28 min, Russian | 7 min, Spanish | Peak memory |
  |---|---|---|---|---|
  | Vulkan, integrated GPU | 98 s | 113 s | 61 s | 7.6 GB |
  | Processor only, 16 threads | 255 s | 199 s | 83 s | 6.8 GB |
  | Processor only, 4 threads | | 287 s | | |

- **Automatic, with no decision asked (owner, 2026-11-25: "as auto as nearly possible but without decision for user"):** once setup is complete, Delia downloads the model by itself, after the speech files and only while the connection is not metered, and makes "On this PC" the engine when none was chosen, in the settings of a genuine first launch only. It is not a setup step: a step keeps setup incomplete until it ends, so a 5 GB download would hold launch at login back (setup R8, R18), and a done step whose file is removed downloads again at launch (R15). Settings > Summaries and the note's Summary area show the download's progress while it runs. On a PC it cannot serve (Windows on ARM, under the memory floor, too little free space) nothing is downloaded and Settings says why in one sentence. Remove frees the space and is remembered, so nothing downloads it again; Download brings it back.
- **Turning it on after an update, or on a metered connection (owner, 2026-11-27: "recheck all settings and etc to make user able after install init local llm too"):** an existing install, whose default is not pending, turns it on in one click: Use On this PC in Settings and in a note with no engine, or Download and use On this PC, which chooses it once the file is in place. On a metered or unknown-cost connection Settings offers Download anyway with the size, whose download no cost stops. Choosing On this PC before its file is there starts the download, or says why the PC cannot run it; until the file is there a click says Delia writes once the download ends, and the notes saved ready meanwhile wait for the file and run once it lands, while On this PC is then the engine.
- **No program is downloaded:** the installer carries the program; only the model is downloaded, through the model download path (models R1-R6).

## Tasks

1. **The language line** (done, #174; its Mac note is in [the Mac hand-off](2026-11-26-mac-handoff.md)):
   - an optional `prompt.closing` in `shared/config/summary.json`, appended after the template's instructions;
   - a new fixture, pending for the Mac;
   - summary rule text. The existing R2 fixture stays as it is.
2. **The owner of the program** (`apps/windows/shell`; done, #174: a start that fails on the graphics chip is made again on the processor for the rest of the launch), under `summary::ask`'s layer, a lease for summaries, follow-ups, Ask, briefs and the engine check:
   - **Start:** the first lease starts the program with an empty environment except `SystemRoot`, `TEMP` and a random per-start `LLAMA_API_KEY`. The argument list is closed and comes from config: `--host 127.0.0.1 --port <n> --offline --no-slots --no-ui --cache-ram 0 -m <file> -c <ctx> -np 1 -n <max> --reasoning off -ngl <n> -t <threads>`. Logging is off, output goes to null, and the program runs from its own folder at below-normal priority, in a kill-on-close job object.
   - **Port:** taken by binding port 0 and closing it. Before the first request Delia confirms that the listener's process is the child (`GetExtendedTcpTable`).
   - **Sending:** only after `/health` answers 200, and only while the child is alive.
   - **Stop:** the last lease ends the program; the summary keeps it for its title request.
   - **Kill:** a recording start, Cancel and any failed request kill the child; a run killed by a recording waits again (summary R24).
   - **No switch:** a failing built-in engine never falls back to another engine, and the MCP server never starts it.
   - **Failures:** a start failure (a missing file or DLL, a blocked program, too little memory) is one plain sentence and pauses automatic runs (summary R26).
   - **Tests:** a test pins the argument list and the environment; a fake child stands in for the program; one hardware test runs the real one.
3. **The `delia` preset ("On this PC")** (done, #174; the default is pending only in the settings of a genuine first launch, `summaryDefaultPending`, summary R30):
   - **Address:** a fixed base `http://127.0.0.1`, to which the lease adds the port. A saved base or model is ignored; editing and the key are refused.
   - **Limits:** `maxRequestChars` 60,000 (a call of about an hour in one request), an answer of at most 4,096 tokens, and its own request limit (1,800 s), since a processor-only PC takes minutes.
   - **Default:** when the download completes and no engine was ever chosen, `delia` is saved as the engine, once.
   - **Automatic runs:** S2's automatic summary treats it as on this computer.
4. **The bundle** (done, #174; [Build](../docs/operations/build.md#the-llamacpp-archive)):
   - **Fetch:** the build takes the zip from the folder `LLAMA_SERVER_ARCHIVE_DIR` names, and Microsoft's VC++ redistributable from the one `VC_REDIST_DIR` names, and checks each one's sha256 itself.
   - **What ships:** an allowlist with each file's sha256 in config (the build fails on a missing or extra file): `llama-server.exe` (a stub), `llama-server-impl.dll`, `llama-common.dll`, `llama.dll`, `mtmd.dll`, `ggml.dll`, `ggml-base.dll`, `libomp.dll`, `ggml-vulkan.dll` and the `ggml-cpu-*.dll` set. Never `llama-connect.exe`, `ggml-rpc*` or the tools.
   - **The VC++ runtime:** `MSVCP140.dll`, `VCRUNTIME140.dll` and `VCRUNTIME140_1.dll` ship app-local, as the program imports them and Delia never needed them, out of Microsoft's redistributable and no older than the newest MSVC toolset among the zip's files (14.51).
   - **Where:** Tauri resources in a folder of their own, not a sidecar.
   - **Listings:** `libraries.json`, NOTICE (MIT; libomp's Apache-2.0 with LLVM exceptions; the VC++ runtime) and `dependencies.md`.
5. **The download, Remove and the default** (done, #174; a download a metered connection stopped goes on at the next launch, summary R30):
   - **When:** at launch and when setup completes, if the model is missing, not removed by the user, and the PC can serve it; one download at a time, after the speech sets; paused while the connection is metered (Windows' connection cost) and resumed when it is not (models R5); nothing runs once it is there.
   - **Where it shows:** Settings > Summaries ("On this PC", with the download's progress and size), and the note's Summary area while no engine can write yet: the progress, Use On this PC once the file is there, or why the PC cannot run it.
   - **Metered:** Download anyway (the size, rounded up), a click whose download the cost check never stops.
   - **Use:** Use On this PC chooses it; without the file, Download and use On this PC saves `summaryUsePending` in `settings.json`, starts the download and chooses it when the file lands, unless the user chose an engine first, which ends it in the same save, as Remove does.
   - **Chosen before the file:** choosing it starts the download, or is refused on an unfit PC with the reason; a click then says it writes once the download ends; an automatic run never starts without the file, so nothing fails or pauses, and the notes saved ready wait for the file, in order, once, and run when it lands while On this PC is the engine.
   - **Not on this PC:** Windows on ARM, below a memory floor in config (16 GB), or less free space than the bytes still missing plus a reserve from config: no download, one sentence in Settings.
   - **Remove:** stops the program first, then deletes the file and its `.part`, and saves that the user removed it; Download clears that.
   - **Words:** they avoid "model", "disk" and "device" (`shared/config/plain-language.json`).
   - **Privacy:** `privacy.md` gets a row for `127.0.0.1`, and the Hugging Face row names this file. AGENTS.md's model downloads already allow it (no call content).

## Owner checks

- A clean Windows 11 without the VC++ redistributable: the program starts.
- A 16 GB PC, and a PC with another GPU vendor or two GPUs.
- SmartScreen, Defender and the firewall with the unsigned child on loopback.
- A real call of about an hour in each language.

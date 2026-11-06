// The Windows speech bench and meeting scorer, the counterpart of the Mac's `delia-speech-bench`
// (docs/development/hardware-tests.md): one measurement per process, written as JSON, driven by
// tools/speech-bench.py. Its request rules, meeting-set checks and scoring run with the normal tests; the
// measurement itself is opt-in. It loads, plans, reads and decodes through Delia's own engine code.

use delia_audio::{SAMPLE_RATE, read_wav_range};
use delia_core::note::Language;
use delia_core::text::{normalized_words, word_distance};
use delia_core::transcript::TimedWord;
use delia_speech::{EngineKind, Recognizer, plan_chunks_from, plan_chunks_up_to, threads};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Instant;

/// The meeting languages the scorer knows, and the three whose rates make the equal-weight mean: the Mac's
/// definitions (docs/development/hardware-tests.md).
const LANGUAGES: [&str; 5] = ["en", "es", "ru", "de", "fr"];
const MEAN_LANGUAGES: [&str; 3] = ["en", "es", "ru"];

/// `shared/config/speech.json`, the file the engine embeds.
fn speech_config() -> Value {
    serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/speech.json"
    )))
    .expect("shared/config/speech.json is valid")
}

/// One run, from `DELIA_BENCH`: JSON that tools/speech-bench.py writes.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Request {
    engine: String,
    mode: String,
    output: PathBuf,
    wav: Option<PathBuf>,
    reference: Option<PathBuf>,
    manifest: Option<PathBuf>,
    /// An explicit folder of the engine's four files, for a set `models.json` does not pin: measurement only.
    set_dir: Option<PathBuf>,
    /// Chunks of at most this many seconds instead of the engine's `maxChunkSeconds`: measurement only.
    max_chunk_seconds: Option<f64>,
    #[serde(default)]
    context: Value,
}

impl Request {
    /// The request and its engine, or why it is refused: `load` takes no input; `transcribe` takes one WAV, with or
    /// without its reference, or one meeting manifest; every path is absolute.
    fn parse(json: &str) -> Result<(Request, EngineKind), String> {
        let request: Request =
            serde_json::from_str(json).map_err(|e| format!("the request: {e}"))?;
        let kind = match request.engine.as_str() {
            "parakeet" => EngineKind::Parakeet,
            "gigaam" => EngineKind::GigaAm,
            other => return Err(format!("the engine is parakeet or gigaam, not {other}")),
        };
        let inputs = match request.mode.as_str() {
            "load" => {
                request.wav.is_none() && request.reference.is_none() && request.manifest.is_none()
            }
            "transcribe" => {
                request.wav.is_some() != request.manifest.is_some()
                    && (request.reference.is_none() || request.wav.is_some())
            }
            other => return Err(format!("the mode is load or transcribe, not {other}")),
        };
        if !inputs {
            return Err(format!("incompatible inputs for {}", request.mode));
        }
        if request
            .max_chunk_seconds
            .is_some_and(|s| !(s.is_finite() && s > 0.0))
        {
            return Err("maxChunkSeconds is a positive number of seconds".into());
        }
        let paths = [
            &request.wav,
            &request.reference,
            &request.manifest,
            &request.set_dir,
        ];
        if let Some(path) = std::iter::once(&request.output)
            .chain(paths.into_iter().flatten())
            .find(|p| !p.is_absolute())
        {
            return Err(format!("every path is absolute: {}", path.display()));
        }
        Ok((request, kind))
    }
}

/// One row of a meeting set's `manifest.json`.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct MeetingItem {
    id: String,
    language: String,
    title: String,
    source_url: String,
    license: String,
    attribution: String,
    start_seconds: f64,
    end_seconds: f64,
    speakers: u32,
    reference_kind: String,
    words: u32,
    seconds: f64,
}

struct MeetingInput {
    item: MeetingItem,
    wav: PathBuf,
    reference: Vec<String>,
    samples: usize,
}

fn safe_id(id: &str) -> bool {
    !id.is_empty()
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// The samples of a complete canonical 16 kHz mono PCM16 WAV: the corpus contract, stricter than the recording
/// reader, which reads a WAV cut short by a crash to its end (recording R14).
fn strict_wav_samples(path: &Path) -> Result<usize, String> {
    let bad = || {
        format!(
            "{}: a WAV must be complete canonical 16 kHz mono PCM16",
            path.display()
        )
    };
    let size = std::fs::metadata(path)
        .map_err(|e| format!("{}: {e}", path.display()))?
        .len();
    let mut h = [0u8; 44];
    std::fs::File::open(path)
        .and_then(|mut f| f.read_exact(&mut h))
        .map_err(|_| bad())?;
    let u16_at = |i: usize| u32::from(u16::from_le_bytes([h[i], h[i + 1]]));
    let u32_at = |i: usize| u32::from_le_bytes([h[i], h[i + 1], h[i + 2], h[i + 3]]);
    let canonical = &h[0..4] == b"RIFF"
        && &h[8..16] == b"WAVEfmt "
        && u32_at(16) == 16
        && u16_at(20) == 1
        && u16_at(22) == 1
        && u32_at(24) == SAMPLE_RATE
        && u32_at(28) == 2 * SAMPLE_RATE
        && u16_at(32) == 2
        && u16_at(34) == 16
        && &h[36..40] == b"data"
        && u64::from(u32_at(4)) + 8 == size
        && u64::from(u32_at(40)) + 44 == size
        && u32_at(40) % 2 == 0;
    if canonical {
        Ok(u32_at(40) as usize / 2)
    } else {
        Err(bad())
    }
}

/// A meeting set as the Mac's bench loads it: every row's metadata, WAV and reference checked before any model loads.
fn load_set(manifest: &Path) -> Result<Vec<MeetingInput>, String> {
    #[derive(Deserialize)]
    struct Manifest {
        items: Vec<MeetingItem>,
    }
    let text =
        std::fs::read_to_string(manifest).map_err(|e| format!("{}: {e}", manifest.display()))?;
    let rows = serde_json::from_str::<Manifest>(&text)
        .map_err(|e| format!("{}: {e}", manifest.display()))?
        .items;
    if rows.is_empty() {
        return Err("the meeting set is empty".into());
    }
    let dir = manifest.parent().unwrap_or(Path::new("."));
    let one = 1.0 / f64::from(SAMPLE_RATE);
    let mut ids = BTreeSet::new();
    let mut set = Vec::new();
    for row in rows {
        let filled = [
            &row.title,
            &row.source_url,
            &row.license,
            &row.attribution,
            &row.reference_kind,
        ]
        .iter()
        .all(|s| !s.trim().is_empty());
        let valid = safe_id(&row.id)
            && ids.insert(row.id.to_lowercase())
            && LANGUAGES.contains(&row.language.as_str())
            && filled
            && (row.source_url.starts_with("https://") || row.source_url.starts_with("http://"))
            && [row.start_seconds, row.end_seconds, row.seconds]
                .iter()
                .all(|x| x.is_finite())
            && row.start_seconds >= 0.0
            && row.end_seconds > row.start_seconds
            && row.seconds > 0.0
            && row.speakers > 0
            && row.words > 0;
        if !valid {
            return Err(format!(
                "invalid meeting metadata or duplicate id: {}",
                row.id
            ));
        }
        let wav = dir.join(format!("{}.wav", row.id));
        let samples = strict_wav_samples(&wav)?;
        if (row.seconds - samples as f64 * one).abs() > one + 1e-12
            || (row.end_seconds - row.start_seconds - row.seconds).abs() > one + 1e-9
        {
            return Err(format!(
                "{}: the duration differs by more than one sample",
                row.id
            ));
        }
        let text = dir.join(format!("{}.txt", row.id));
        let reference = normalized_words(
            &std::fs::read_to_string(&text).map_err(|e| format!("{}: {e}", text.display()))?,
        );
        if reference.is_empty() {
            return Err(format!(
                "{}: the reference holds no normalized words",
                row.id
            ));
        }
        set.push(MeetingInput {
            item: row,
            wav,
            reference,
            samples,
        });
    }
    Ok(set)
}

/// The items `kind` decodes: Parakeet every one, as the Mac compares it on every language; GigaAM those whose
/// language Delia routes to it (speech R8).
fn routed(set: Vec<MeetingInput>, kind: EngineKind) -> Vec<MeetingInput> {
    set.into_iter()
        .filter(|input| {
            let language = Language::parse(&input.item.language).unwrap_or(Language::Auto);
            kind == EngineKind::Parakeet || EngineKind::for_language(language) == kind
        })
        .collect()
}

/// The word errors by kind, from one minimum-edit alignment of the hypothesis with the reference.
#[derive(Clone, Copy, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct Edits {
    insertions: usize,
    deletions: usize,
    substitutions: usize,
}

impl std::ops::AddAssign for Edits {
    fn add_assign(&mut self, other: Edits) {
        self.insertions += other.insertions;
        self.deletions += other.deletions;
        self.substitutions += other.substitutions;
    }
}

/// `word_distance` split into insertions, deletions and substitutions: the edit table it fills, walked back from the
/// end. Where several alignments are as short, a match or substitution goes first, then a deletion, then an insertion.
fn edits(reference: &[String], hypothesis: &[String]) -> Edits {
    let width = hypothesis.len() + 1;
    let mut table = vec![0u32; (reference.len() + 1) * width];
    let at = |i: usize, j: usize| i * width + j;
    for i in 0..=reference.len() {
        for j in 0..width {
            table[at(i, j)] = match (i, j) {
                (0, _) | (_, 0) => (i + j) as u32,
                _ => (table[at(i - 1, j - 1)] + u32::from(reference[i - 1] != hypothesis[j - 1]))
                    .min(table[at(i - 1, j)] + 1)
                    .min(table[at(i, j - 1)] + 1),
            };
        }
    }
    let (mut i, mut j, mut edits) = (reference.len(), hypothesis.len(), Edits::default());
    while i > 0 || j > 0 {
        let here = table[at(i, j)];
        if i > 0 && j > 0 {
            let changed = u32::from(reference[i - 1] != hypothesis[j - 1]);
            if here == table[at(i - 1, j - 1)] + changed {
                edits.substitutions += changed as usize;
                (i, j) = (i - 1, j - 1);
                continue;
            }
        }
        if i > 0 && here == table[at(i - 1, j)] + 1 {
            edits.deletions += 1;
            i -= 1;
        } else {
            edits.insertions += 1;
            j -= 1;
        }
    }
    edits
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ItemScore {
    id: String,
    language: String,
    manifest: MeetingItem,
    reference_words: usize,
    word_errors: usize,
    #[serde(flatten)]
    edits: Edits,
    wer: f64,
    decoded_words: usize,
}

#[derive(Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct LanguageScore {
    reference_words: usize,
    word_errors: usize,
    #[serde(flatten)]
    edits: Edits,
    items: usize,
    wer: f64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct Scores {
    items: Vec<ItemScore>,
    languages: BTreeMap<String, LanguageScore>,
    three_language_mean: Option<f64>,
    #[serde(rename = "wordWeightedWER")]
    word_weighted_wer: f64,
}

/// Every item scored against its hypothesis as the Mac scores it (speech R7): a language's rate is its errors over
/// its normalized reference words, the mean weights en, es and ru equally and exists only with all three, and the
/// word-weighted rate pools every item. Rates are fractions.
fn score_texts(set: &[MeetingInput], texts: &BTreeMap<String, String>) -> Result<Scores, String> {
    let ids: BTreeSet<&str> = set.iter().map(|input| input.item.id.as_str()).collect();
    if set.is_empty()
        || texts.len() != set.len()
        || texts.keys().any(|id| !ids.contains(id.as_str()))
    {
        return Err("hypotheses must name every item exactly once".into());
    }
    let mut items = Vec::new();
    let mut languages: BTreeMap<String, LanguageScore> = BTreeMap::new();
    for input in set {
        let hypothesis = normalized_words(&texts[&input.item.id]);
        let errors = word_distance(&input.reference, &hypothesis);
        let split = edits(&input.reference, &hypothesis);
        assert_eq!(
            split.insertions + split.deletions + split.substitutions,
            errors
        );
        let language = languages.entry(input.item.language.clone()).or_default();
        language.reference_words += input.reference.len();
        language.word_errors += errors;
        language.edits += split;
        language.items += 1;
        language.wer = language.word_errors as f64 / language.reference_words as f64;
        items.push(ItemScore {
            id: input.item.id.clone(),
            language: input.item.language.clone(),
            manifest: input.item.clone(),
            reference_words: input.reference.len(),
            word_errors: errors,
            edits: split,
            wer: errors as f64 / input.reference.len() as f64,
            decoded_words: hypothesis.len(),
        });
    }
    let three_language_mean = MEAN_LANGUAGES
        .iter()
        .map(|l| languages.get(*l).map(|score| score.wer))
        .collect::<Option<Vec<f64>>>()
        .map(|rates| rates.iter().sum::<f64>() / rates.len() as f64);
    let errors: usize = items.iter().map(|i| i.word_errors).sum();
    let words: usize = items.iter().map(|i| i.reference_words).sum();
    Ok(Scores {
        items,
        languages,
        three_language_mean,
        word_weighted_wer: errors as f64 / words as f64,
    })
}

/// A WAV transcribed as the runner transcribes a recording (delia-notes `runner.rs`): planned one chunk's worth at a
/// time in chunks of at most `max_seconds`, each non-silent chunk read again and decoded in order (R2, R3). A failed
/// read or a chunk with no result fails it.
fn transcribe_wav(
    wav: &Path,
    total: usize,
    max_seconds: f64,
    mut decode: impl FnMut(&[f32], f64) -> Option<Vec<TimedWord>>,
) -> Result<Vec<TimedWord>, String> {
    let read = |offset, len| read_wav_range(wav, offset, len);
    let chunks = plan_chunks_up_to(total, max_seconds, read)
        .map_err(|e| format!("{}: planning: {e}", wav.display()))?;
    let mut words = Vec::new();
    for chunk in chunks.iter().filter(|chunk| !chunk.silent) {
        let audio = read(chunk.offset, chunk.len)
            .map_err(|e| format!("{}: reading: {e}", wav.display()))?;
        let offset = chunk.offset as f64 / f64::from(SAMPLE_RATE);
        words.extend(decode(&audio, offset).ok_or("a chunk gave no result")?);
    }
    Ok(words)
}

fn text(words: &[TimedWord]) -> String {
    words
        .iter()
        .map(|w| w.text.as_str())
        .collect::<Vec<_>>()
        .join(" ")
}

/// The process's CPU time so far, user plus kernel, every thread, in seconds.
fn cpu_seconds() -> f64 {
    use windows_sys::Win32::Foundation::FILETIME;
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, GetProcessTimes};
    let (mut created, mut exited, mut kernel, mut user) = Default::default();
    // SAFETY: the process's own pseudo-handle and four FILETIMEs for the call to fill.
    let ok = unsafe {
        GetProcessTimes(
            GetCurrentProcess(),
            &mut created,
            &mut exited,
            &mut kernel,
            &mut user,
        )
    };
    assert_ne!(ok, 0, "GetProcessTimes failed: no CPU numbers");
    let seconds = |t: FILETIME| {
        ((u64::from(t.dwHighDateTime) << 32) | u64::from(t.dwLowDateTime)) as f64 / 1e7
    };
    seconds(kernel) + seconds(user)
}

/// The process's memory: (peak commit charge, commit charge now, peak working set), in bytes.
fn memory() -> (usize, usize, usize) {
    use windows_sys::Win32::System::ProcessStatus::{
        K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS, PROCESS_MEMORY_COUNTERS_EX,
    };
    use windows_sys::Win32::System::Threading::GetCurrentProcess;
    let mut m = PROCESS_MEMORY_COUNTERS_EX {
        cb: size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32,
        ..Default::default()
    };
    // SAFETY: the process's own pseudo-handle and a PROCESS_MEMORY_COUNTERS_EX of the size `cb` names.
    let ok = unsafe {
        K32GetProcessMemoryInfo(
            GetCurrentProcess(),
            (&raw mut m).cast::<PROCESS_MEMORY_COUNTERS>(),
            m.cb,
        )
    };
    assert_ne!(ok, 0, "GetProcessMemoryInfo failed: no memory numbers");
    (m.PeakPagefileUsage, m.PrivateUsage, m.PeakWorkingSetSize)
}

/// The result as JSON in a new file: an existing file is never replaced, and a failed write leaves none.
fn write_new(path: &Path, result: &Value) -> Result<(), String> {
    let json = serde_json::to_string_pretty(result).map_err(|e| e.to_string())? + "\n";
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(|e| format!("{}: {e}", path.display()))?;
    let written = file.write_all(json.as_bytes());
    drop(file);
    written.map_err(|e| {
        let _ = std::fs::remove_file(path);
        format!("{}: {e}", path.display())
    })
}

/// One measurement: the inputs checked, then the engine loaded and warmed up, then the mode's work timed.
fn run(request: &Request, kind: EngineKind) -> Result<Value, String> {
    if request.output.exists() {
        return Err("the output exists: a result is never replaced".into());
    }
    let config = speech_config();
    let min_decode_seconds = config["minDecodeSeconds"]
        .as_f64()
        .expect("minDecodeSeconds");
    let configured = i32::try_from(config["threads"].as_i64().expect("threads")).expect("threads");
    let available = std::thread::available_parallelism().map_or(1, |n| n.get());
    let models = std::env::var_os("DELIA_MODELS_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            delia_store::DataDir::system()
                .expect("the data folder")
                .root()
                .join("models")
        });
    // Every input is checked before a model loads.
    let set = match &request.manifest {
        Some(manifest) => {
            let set = routed(load_set(manifest)?, kind);
            if set.is_empty() {
                return Err(format!("no item of the set is for {}", request.engine));
            }
            set
        }
        None => Vec::new(),
    };
    let single = request.wav.as_deref().map(strict_wav_samples).transpose()?;
    let reference = match &request.reference {
        Some(path) => {
            let words = normalized_words(
                &std::fs::read_to_string(path).map_err(|e| format!("{}: {e}", path.display()))?,
            );
            if words.is_empty() {
                return Err("the reference holds no words".into());
            }
            Some(words)
        }
        None => None,
    };

    // Load, then the first decode of `minDecodeSeconds` of near-silence: the load time and when the engine answers.
    let load = || -> Result<(Recognizer, f64, f64), String> {
        let started = Instant::now();
        let recognizer = match &request.set_dir {
            Some(dir) => Recognizer::load_dir(dir, kind),
            None => Recognizer::load(&models, kind),
        }
        .map_err(|e| format!("{e:?}"))?;
        let load_seconds = started.elapsed().as_secs_f64();
        let warm_up = vec![0.001; (min_decode_seconds * f64::from(SAMPLE_RATE)) as usize];
        recognizer
            .decode(&warm_up, 0.0)
            .ok_or("the first decode gave no result")?;
        Ok((recognizer, load_seconds, started.elapsed().as_secs_f64()))
    };

    let max_chunk_seconds = request
        .max_chunk_seconds
        .unwrap_or_else(|| kind.max_chunk_seconds());
    let wall = Instant::now();
    let mut result = json!({
        "engine": request.engine,
        "mode": request.mode,
        "set": request.set_dir.is_none().then(|| kind.set()),
        "setDir": request.set_dir.clone().unwrap_or_else(|| models.join(kind.set())),
        "manifestChecked": request.set_dir.is_none(),
        "threads": threads(configured, available),
        "logicalProcessors": available,
        "maxChunkSeconds": max_chunk_seconds,
        "configuredMaxChunkSeconds": kind.max_chunk_seconds(),
        "minDecodeSeconds": min_decode_seconds,
        "memorySource": "GetProcessMemoryInfo: PeakPagefileUsage and PrivateUsage (commit charge), PeakWorkingSetSize",
        "context": request.context,
    });
    let audio_seconds = |samples: usize| samples as f64 / f64::from(SAMPLE_RATE);
    let mut engines = Vec::new();
    if request.mode == "load" {
        // Two loads, the first kept alive, as the Mac's `load` mode does.
        let (first, first_load, first_ready) = load()?;
        let (second, second_load, second_ready) = load()?;
        result["loadSeconds"] = json!(first_load);
        result["readySeconds"] = json!(first_ready);
        result["secondLoadSeconds"] = json!(second_load);
        result["secondReadySeconds"] = json!(second_ready);
        engines.extend([first, second]);
    } else {
        let (recognizer, load_seconds, ready_seconds) = load()?;
        result["loadSeconds"] = json!(load_seconds);
        result["readySeconds"] = json!(ready_seconds);
        let (mut decode_seconds, mut decode_cpu_seconds) = (0.0, 0.0);
        let mut decode = |wav: &Path, total: usize| -> Result<Vec<TimedWord>, String> {
            let (cpu, started) = (cpu_seconds(), Instant::now());
            let words = transcribe_wav(wav, total, max_chunk_seconds, |chunk, offset| {
                recognizer.decode(chunk, offset)
            })?;
            decode_seconds += started.elapsed().as_secs_f64();
            decode_cpu_seconds += cpu_seconds() - cpu;
            Ok(words)
        };
        let total = if let (Some(wav), Some(samples)) = (&request.wav, single) {
            let words = decode(wav, samples)?;
            result["wav"] = json!(wav);
            result["words"] = json!(words.len());
            // Each word with its times on the WAV's timeline (R5), for checking word times (R11) afterwards.
            result["timedWords"] = json!(
                words
                    .iter()
                    .map(|w| json!([w.text, w.start, w.end]))
                    .collect::<Vec<_>>()
            );
            if let Some(reference) = &reference {
                let hypothesis = normalized_words(&text(&words));
                let errors = word_distance(reference, &hypothesis);
                result["referenceWords"] = json!(reference.len());
                result["wordErrors"] = json!(errors);
                for (key, value) in json!(edits(reference, &hypothesis))
                    .as_object()
                    .expect("an object")
                {
                    result[key] = value.clone();
                }
                result["wer"] = json!(errors as f64 / reference.len() as f64);
            }
            samples
        } else {
            let mut texts = BTreeMap::new();
            for input in &set {
                let words = decode(&input.wav, input.samples)?;
                texts.insert(input.item.id.clone(), text(&words));
            }
            let scores =
                serde_json::to_value(score_texts(&set, &texts)?).map_err(|e| e.to_string())?;
            for (key, value) in scores.as_object().expect("an object") {
                result[key] = value.clone();
            }
            result["manifest"] = json!(request.manifest);
            set.iter().map(|input| input.samples).sum()
        };
        result["audioSeconds"] = json!(audio_seconds(total));
        result["decodeSeconds"] = json!(decode_seconds);
        result["decodeCpuSeconds"] = json!(decode_cpu_seconds);
        // Audio seconds per decode second, as the Mac counts it: larger is faster.
        result["realTimeFactor"] = json!(audio_seconds(total) / decode_seconds);
        engines.push(recognizer);
    }
    let (peak_private, private, peak_working_set) = memory();
    result["wallSeconds"] = json!(wall.elapsed().as_secs_f64());
    result["cpuSeconds"] = json!(cpu_seconds());
    result["peakPrivateBytes"] = json!(peak_private);
    result["privateBytes"] = json!(private);
    result["peakWorkingSetBytes"] = json!(peak_working_set);
    drop(engines);
    Ok(result)
}

#[test]
#[ignore = "hardware: loads a speech engine from the models folder or an explicit folder and measures one bench run described by DELIA_BENCH; run it through tools/speech-bench.py; DELIA_HW_TESTS=1"]
fn speech_bench() {
    assert!(
        std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
        "speech_bench loads a speech model: set DELIA_HW_TESTS=1 and run it through tools/speech-bench.py"
    );
    let json =
        std::env::var("DELIA_BENCH").expect("DELIA_BENCH: run it through tools/speech-bench.py");
    let (request, kind) = Request::parse(&json).unwrap_or_else(|e| panic!("{e}"));
    let result = run(&request, kind).unwrap_or_else(|e| panic!("{e}"));
    write_new(&request.output, &result).unwrap_or_else(|e| panic!("{e}"));
}

// The Mac's bench tests (apps/mac/Packages/DeliaKit/Tests/DeliaSpeechBenchTests/BenchTests.swift), replayed.

struct Fixture(PathBuf);

impl Fixture {
    fn new(name: &str) -> Fixture {
        let dir = std::env::temp_dir().join(format!("delia-bench-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        Fixture(dir)
    }

    fn manifest(&self) -> PathBuf {
        self.0.join("manifest.json")
    }

    /// A WAV and a reference for `id`, and its manifest row.
    fn item(&self, id: &str, language: &str, reference: &str, samples: &[i16]) -> Value {
        std::fs::write(self.0.join(format!("{id}.txt")), reference).unwrap();
        let data = 2 * samples.len() as u32;
        let mut wav = Vec::new();
        wav.extend(b"RIFF");
        wav.extend((36 + data).to_le_bytes());
        wav.extend(b"WAVEfmt ");
        wav.extend(16u32.to_le_bytes());
        wav.extend([1u8, 0, 1, 0]);
        wav.extend(SAMPLE_RATE.to_le_bytes());
        wav.extend((2 * SAMPLE_RATE).to_le_bytes());
        wav.extend([2u8, 0, 16, 0]);
        wav.extend(b"data");
        wav.extend(data.to_le_bytes());
        wav.extend(samples.iter().flat_map(|s| s.to_le_bytes()));
        std::fs::write(self.0.join(format!("{id}.wav")), wav).unwrap();
        let seconds = samples.len() as f64 / f64::from(SAMPLE_RATE);
        json!({"id": id, "language": language, "title": id, "sourceUrl": "https://example.org/source",
               "license": "CC0-1.0", "attribution": "test", "startSeconds": 0, "endSeconds": seconds,
               "speakers": 1, "referenceKind": "verbatim", "words": 999, "seconds": seconds})
    }

    fn save(&self, rows: &[Value]) {
        std::fs::write(self.manifest(), json!({"items": rows}).to_string()).unwrap();
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn texts(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
    pairs
        .iter()
        .map(|(id, text)| (id.to_string(), text.to_string()))
        .collect()
}

#[test]
fn every_meeting_uses_delias_exact_chunks_and_every_reference_is_scored() {
    // spec: speech R2 R3
    let f = Fixture::new("chunks");
    // Longer than one Parakeet chunk, so the plan cuts it.
    let seconds = EngineKind::Parakeet.max_chunk_seconds() as usize + 3;
    let pcm: Vec<i16> = (0..seconds * SAMPLE_RATE as usize)
        .map(|i| ((i * 7919) % 2001) as i16 - 1000)
        .collect();
    f.save(&[
        f.item("a", "en", "one two", &pcm),
        f.item("b", "es", "tres", &[0, 0]),
    ]);
    let set = load_set(&f.manifest()).unwrap();

    let mut answers = ["one", "two", "extra"].into_iter();
    let mut calls: Vec<(Vec<f32>, f64)> = Vec::new();
    let mut texts = BTreeMap::new();
    for input in &set {
        let words = transcribe_wav(
            &input.wav,
            input.samples,
            EngineKind::Parakeet.max_chunk_seconds(),
            |chunk, offset| {
                calls.push((chunk.to_vec(), offset));
                let word = answers.next()?;
                Some(vec![TimedWord {
                    text: word.into(),
                    start: offset,
                    end: offset,
                }])
            },
        )
        .unwrap();
        texts.insert(input.item.id.clone(), text(&words));
    }
    let read = |offset, len| read_wav_range(&set[0].wav, offset, len);
    let expected: Vec<_> = plan_chunks_from(set[0].samples, EngineKind::Parakeet, read)
        .unwrap()
        .into_iter()
        .filter(|chunk| !chunk.silent)
        .collect();
    assert!(expected.len() > 1, "the audio is cut");
    assert_eq!(
        calls.len(),
        expected.len(),
        "the silent item decodes nothing"
    );
    for ((samples, offset), chunk) in calls.iter().zip(&expected) {
        assert_eq!(*offset, chunk.offset as f64 / f64::from(SAMPLE_RATE));
        assert_eq!(*samples, read(chunk.offset, chunk.len).unwrap());
    }
    let scores = score_texts(&set, &texts).unwrap();
    assert_eq!(
        scores
            .items
            .iter()
            .map(|i| i.id.as_str())
            .collect::<Vec<_>>(),
        ["a", "b"]
    );
    assert_eq!(
        scores.items[0].manifest.words, 999,
        "the manifest's words are metadata"
    );
    assert_eq!(scores.items[0].reference_words, 2);
    assert_eq!(scores.items[0].word_errors, 0);
    assert_eq!(
        scores.items[1].word_errors, 1,
        "silence is scored as deletion, not omitted"
    );
    assert_eq!(scores.items[1].edits.deletions, 1);
    assert_eq!(scores.languages["es"].edits.deletions, 1);
}

#[test]
fn a_chunk_length_given_to_the_bench_plans_delias_chunks_at_that_length() {
    // spec: speech R2
    let f = Fixture::new("override");
    let pcm: Vec<i16> = (0..50 * SAMPLE_RATE as usize)
        .map(|i| ((i * 7919) % 2001) as i16 - 1000)
        .collect();
    f.save(&[f.item("a", "en", "one", &pcm)]);
    let set = load_set(&f.manifest()).unwrap();
    let read = |offset, len| read_wav_range(&set[0].wav, offset, len);
    for kind in [EngineKind::Parakeet, EngineKind::GigaAm] {
        assert_eq!(
            plan_chunks_up_to(set[0].samples, kind.max_chunk_seconds(), read).unwrap(),
            plan_chunks_from(set[0].samples, kind, read).unwrap(),
            "the configured length plans as the product plans"
        );
    }
    for seconds in [14.96_f64, 20.0] {
        let mut calls = Vec::new();
        transcribe_wav(&set[0].wav, set[0].samples, seconds, |chunk, offset| {
            calls.push((chunk.len(), offset));
            Some(Vec::new())
        })
        .unwrap();
        let expected: Vec<_> = plan_chunks_up_to(set[0].samples, seconds, read)
            .unwrap()
            .into_iter()
            .map(|c| (c.len, c.offset as f64 / f64::from(SAMPLE_RATE)))
            .collect();
        assert_eq!(calls, expected, "{seconds} s");
        assert!(
            calls.len() >= (50.0 / seconds).ceil() as usize,
            "{seconds} s"
        );
        let most = (seconds * f64::from(SAMPLE_RATE)) as usize;
        assert!(calls.iter().all(|&(len, _)| len <= most), "{seconds} s");
    }
}

#[test]
fn word_errors_split_into_insertions_deletions_and_substitutions() {
    // spec: speech R7
    let words = |s: &str| s.split_whitespace().map(str::to_string).collect::<Vec<_>>();
    for (reference, hypothesis, expected) in [
        ("a b c d", "a x c d e", (1, 0, 1)),
        ("a b c", "", (0, 3, 0)),
        ("", "a b", (2, 0, 0)),
        ("a b c d e f", "a c d f", (0, 2, 0)),
        ("a b c", "a b c", (0, 0, 0)),
        ("one two three four", "two three four five", (1, 1, 0)),
    ] {
        let (r, h) = (words(reference), words(hypothesis));
        let e = edits(&r, &h);
        assert_eq!(
            (e.insertions, e.deletions, e.substitutions),
            expected,
            "{reference:?} against {hypothesis:?}"
        );
        assert_eq!(
            e.insertions + e.deletions + e.substitutions,
            word_distance(&r, &h)
        );
    }
}

#[test]
fn language_rates_are_word_weighted_and_the_three_languages_have_equal_weight() {
    // spec: speech R7
    let f = Fixture::new("languages");
    f.save(&[
        f.item("a", "en", "one", &[1, 2, 3, 4, 5]),
        f.item("b", "en", "one two three", &[1, 2, 3, 4, 5]),
        f.item("c", "es", "tres", &[1, 2, 3, 4, 5]),
        f.item("d", "ru", "ёж", &[1, 2, 3, 4, 5]),
        f.item("e", "de", "ja", &[1, 2, 3, 4, 5]),
        f.item("f", "fr", "oui", &[1, 2, 3, 4, 5]),
    ]);
    let set = load_set(&f.manifest()).unwrap();
    let hypotheses = texts(&[
        ("a", "bad"),
        ("b", "one two three"),
        ("c", "bad"),
        ("d", "ЕЖ!"),
        ("e", ""),
        ("f", ""),
    ]);
    let scores = score_texts(&set, &hypotheses).unwrap();
    assert_eq!(scores.languages["en"].wer, 0.25);
    assert_eq!(scores.languages["en"].edits.substitutions, 1);
    assert_eq!(scores.languages["de"].edits.deletions, 1);
    assert_eq!(scores.languages["ru"].wer, 0.0);
    assert_eq!(scores.languages.len(), 5);
    assert_eq!(scores.three_language_mean, Some((0.25 + 1.0) / 3.0));
    assert_eq!(scores.word_weighted_wer, 4.0 / 8.0);
    // Without one of en, es and ru there is no mean; de and fr never change it.
    let no_spanish: Vec<MeetingInput> = load_set(&f.manifest())
        .unwrap()
        .into_iter()
        .filter(|input| input.item.language != "es")
        .collect();
    let mut without = hypotheses.clone();
    without.remove("c");
    assert_eq!(
        score_texts(&no_spanish, &without)
            .unwrap()
            .three_language_mean,
        None
    );
    // Every item exactly once.
    let mut missing = hypotheses.clone();
    missing.remove("a");
    assert!(score_texts(&set, &missing).is_err());
    let mut extra = hypotheses;
    extra.insert("z".into(), String::new());
    assert!(score_texts(&set, &extra).is_err());
}

#[test]
fn unicode_scoring_uses_the_shared_normalizer_exactly() {
    // spec: speech R7
    let f = Fixture::new("unicode");
    f.save(&[f.item("a", "ru", "Ёж, 42! café e\u{301}", &[1, 2, 3, 4, 5])]);
    let expected = normalized_words("Ёж, 42! café e\u{301}");
    let actual = normalized_words("еж 42 CAFÉ é");
    let scores = score_texts(
        &load_set(&f.manifest()).unwrap(),
        &texts(&[("a", "еж 42 CAFÉ é")]),
    )
    .unwrap();
    assert_eq!(
        scores.items[0].word_errors,
        word_distance(&expected, &actual)
    );
    assert_eq!(scores.items[0].reference_words, expected.len());
}

#[test]
fn malformed_meeting_inputs_are_refused_before_decoding() {
    let f = Fixture::new("malformed");
    let valid = f.item("a", "en", "one", &[1, 2, 3, 4, 5]);
    let refused = |rows: &[Value]| {
        f.save(rows);
        load_set(&f.manifest()).is_err()
    };
    assert!(refused(&[]));
    assert!(refused(&[valid.clone(), valid.clone()]));
    let mut upper = valid.clone();
    upper["id"] = json!("A");
    assert!(
        refused(&[valid.clone(), upper]),
        "ids differing only in case collide"
    );
    for (key, value) in [
        ("id", "../escape"),
        ("id", "C:\\escape"),
        ("id", "a.part"),
        ("language", "english"),
        ("title", ""),
        ("sourceUrl", ""),
        ("sourceUrl", "file:///a"),
        ("license", " "),
        ("attribution", ""),
        ("referenceKind", ""),
    ] {
        let mut bad = valid.clone();
        bad[key] = json!(value);
        assert!(refused(&[bad]), "{key} = {value:?}");
    }
    for key in valid.as_object().unwrap().keys() {
        let mut bad = valid.clone();
        bad.as_object_mut().unwrap().remove(key);
        assert!(refused(&[bad]), "without {key}");
    }
    for (key, value) in [
        ("seconds", 1.0),
        ("speakers", 0.0),
        ("words", -1.0),
        ("startSeconds", -1.0),
    ] {
        let mut bad = valid.clone();
        bad[key] = json!(value);
        assert!(refused(&[bad]), "{key} = {value}");
    }
    assert!(!refused(std::slice::from_ref(&valid)));
    std::fs::write(f.0.join("a.txt"), "---").unwrap();
    assert!(
        refused(std::slice::from_ref(&valid)),
        "a reference with no words"
    );
    std::fs::write(f.0.join("a.txt"), "one").unwrap();
    let wav = f.0.join("a.wav");
    let original = std::fs::read(&wav).unwrap();
    for index in [0, 8, 12, 16, 20, 22, 24, 28, 32, 34, 36, 40] {
        let mut bad = original.clone();
        bad[index] ^= 1;
        std::fs::write(&wav, bad).unwrap();
        assert!(refused(std::slice::from_ref(&valid)), "header byte {index}");
    }
    std::fs::write(&wav, &original[..original.len() - 1]).unwrap();
    assert!(refused(std::slice::from_ref(&valid)), "a truncated WAV");
    std::fs::remove_file(&wav).unwrap();
    assert!(refused(std::slice::from_ref(&valid)), "a missing WAV");
    std::fs::write(&wav, &original).unwrap();
    std::fs::remove_file(f.0.join("a.txt")).unwrap();
    assert!(refused(&[valid]), "a missing reference");
}

#[test]
fn a_failed_decode_fails_the_run_and_a_result_is_never_replaced() {
    // spec: speech R3
    let f = Fixture::new("failed");
    f.save(&[f.item("a", "ru", "one", &[1, 2, 3, 4, 5])]);
    let set = load_set(&f.manifest()).unwrap();
    let seconds = EngineKind::GigaAm.max_chunk_seconds();
    assert!(transcribe_wav(&set[0].wav, set[0].samples, seconds, |_, _| None).is_err());
    let output = f.0.join("result.json");
    std::fs::write(&output, "keep").unwrap();
    assert!(write_new(&output, &json!({"complete": true})).is_err());
    assert_eq!(std::fs::read_to_string(&output).unwrap(), "keep");
    std::fs::remove_file(&output).unwrap();
    write_new(&output, &json!({"complete": true})).unwrap();
    assert!(
        std::fs::read_to_string(&output)
            .unwrap()
            .contains("\"complete\": true")
    );
}

#[test]
fn requests_refuse_incompatible_inputs_and_relative_paths() {
    let dir = std::env::temp_dir();
    let path = |name: &str| json!(dir.join(name));
    let base = json!({"engine": "parakeet", "mode": "transcribe", "output": path("out.json"),
                      "manifest": path("manifest.json")});
    let parse = |request: &Value| Request::parse(&request.to_string());
    assert_eq!(parse(&base).unwrap().1, EngineKind::Parakeet);
    let with = |key: &str, value: Value| {
        let mut request = base.clone();
        request[key] = value;
        request
    };
    for (key, value) in [
        ("reference", path("a.txt")),
        ("wav", path("a.wav")),
        ("hour", json!(true)),
        ("variant", json!("ultra")),
        ("engine", json!("whisper")),
        ("mode", json!("placement")),
    ] {
        assert!(parse(&with(key, value.clone())).is_err(), "{key} = {value}");
    }
    for key in ["output", "manifest"] {
        assert!(
            parse(&with(key, json!("relative.json"))).is_err(),
            "a relative {key}"
        );
    }
    assert!(
        parse(&with("setDir", json!("models"))).is_err(),
        "a relative set folder"
    );
    assert!(parse(&with("setDir", path("candidate"))).is_ok());
    let (overridden, _) = parse(&with("maxChunkSeconds", json!(14.96))).unwrap();
    assert_eq!(overridden.max_chunk_seconds, Some(14.96));
    assert_eq!(parse(&base).unwrap().0.max_chunk_seconds, None);
    for value in [json!(0), json!(-20), json!("20")] {
        assert!(
            parse(&with("maxChunkSeconds", value.clone())).is_err(),
            "maxChunkSeconds = {value}"
        );
    }
    let single = json!({"engine": "gigaam", "mode": "transcribe", "output": path("out.json"), "wav": path("a.wav")});
    assert_eq!(parse(&single).unwrap().1, EngineKind::GigaAm);
    let mut referenced = single.clone();
    referenced["reference"] = path("a.txt");
    assert!(parse(&referenced).is_ok());
    let load = json!({"engine": "parakeet", "mode": "load", "output": path("out.json")});
    assert!(parse(&load).is_ok());
    let mut loaded = load.clone();
    loaded["wav"] = path("a.wav");
    assert!(parse(&loaded).is_err(), "load takes no input");
    let mut nothing = single;
    nothing.as_object_mut().unwrap().remove("wav");
    assert!(parse(&nothing).is_err(), "transcribe needs an input");
}

#[test]
fn gigaam_takes_only_the_items_delia_routes_to_it() {
    // spec: speech R8
    let f = Fixture::new("routed");
    f.save(&[
        f.item("en-a", "en", "one", &[1, 2, 3]),
        f.item("ru-a", "ru", "один", &[1, 2, 3]),
    ]);
    let ids = |kind| {
        routed(load_set(&f.manifest()).unwrap(), kind)
            .into_iter()
            .map(|i| i.item.id)
            .collect::<Vec<_>>()
    };
    assert_eq!(ids(EngineKind::Parakeet), ["en-a", "ru-a"]);
    assert_eq!(ids(EngineKind::GigaAm), ["ru-a"]);
}

#[test]
fn the_speech_references_are_canonical_wavs() {
    let fixtures = Path::new(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/fixtures/speech"
    ));
    for name in ["librispeech-6930-75918", "fleurs-es", "fleurs-ru"] {
        let samples = strict_wav_samples(&fixtures.join(format!("{name}.wav"))).unwrap();
        assert!(samples > 0, "{name}");
    }
}

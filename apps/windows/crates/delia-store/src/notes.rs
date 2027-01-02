// Spec: docs/specs/note.md
//! The note store: one folder per note in `<data>/notes`, holding `note.json` and the call's audio (R5 to R8).

use crate::losses_file::LossesFile;
use crate::marks_file::MarksFile;
use crate::meeting_file::MeetingFile;
use crate::note_file::{parse_note, valid_id, write_note};
use crate::stop_file::StopFile;
use crate::summary_file::{Loaded, SummaryFile};
use crate::title_file::TitleFile;
use crate::{DataDir, write_atomic};
use delia_core::note::{Note, NoteHeader, SourceKind};
use std::cmp::Reverse;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

const FOLDER: &str = "notes";
const FILE: &str = "note.json";

pub struct NoteStore {
    root: PathBuf,
}

/// Recording R31, R32. Only a regular file has audio. A different entry at its
/// name prevents transcription from silently treating that source as absent.
pub enum AudioEntry {
    Missing,
    Other,
    File(u64),
}

/// The notes that could be read, newest first, as their headers (R15), and the names of the folders whose note could
/// not be.
pub struct Listing {
    pub notes: Vec<NoteHeader>,
    pub unreadable: Vec<String>,
    /// Why the notes folder itself could not be read, for the caller to log or answer; the store logs nothing, as the
    /// local MCP server reads with it (mcp R2).
    pub folder_error: Option<io::Error>,
}

impl NoteStore {
    /// The notes folder of the data folder, created, with the temp files of a write cut short by a kill removed
    /// from each note's folder. Only a launch opens it: later, the sweep could remove the temp file of a write that
    /// is running and not renamed yet, so everything else uses the store the launch opened (`Notes::store`).
    pub fn open(dir: &DataDir) -> io::Result<NoteStore> {
        let store = NoteStore::at(NoteStore::folder_in(dir))?;
        // An import cut short by a kill left its sound in the notes folder itself (import R3).
        crate::remove_stale_temps(&store.root);
        if let Ok(entries) = fs::read_dir(&store.root) {
            for entry in entries.flatten() {
                crate::remove_stale_temps(&entry.path());
            }
        }
        Ok(store)
    }

    /// `<data>/notes`, the folder `open` keeps the notes in.
    pub fn folder_in(dir: &DataDir) -> PathBuf {
        dir.root().join(FOLDER)
    }

    /// The notes folder of the data folder at `data_root`, as it is: nothing is created or swept, for a reader beside
    /// the running app (mcp R2).
    pub fn existing(data_root: &Path) -> NoteStore {
        NoteStore {
            root: data_root.join(FOLDER),
        }
    }

    /// The notes folder this store reads.
    pub fn root(&self) -> &Path {
        &self.root
    }

    /// A note store at `root`, created. For tests.
    pub fn at(root: PathBuf) -> io::Result<NoteStore> {
        fs::create_dir_all(&root)?;
        Ok(NoteStore { root })
    }

    /// Import R3: where an imported file's sound is written before its note exists: a temp file in the notes folder,
    /// which no listing reads and the next launch removes.
    pub fn import_temp(&self) -> io::Result<PathBuf> {
        crate::atomic::temp_path(&self.root.join("import.wav"))
    }

    /// Makes a new note's folder and returns its id: `start_ms`, or the first larger number not taken (R8).
    pub fn create(&self, start_ms: i64) -> io::Result<String> {
        let mut n = start_ms;
        loop {
            let id = n.to_string();
            match fs::create_dir(self.root.join(&id)) {
                Ok(()) => return Ok(id),
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => n += 1,
                Err(e) => return Err(e),
            }
        }
    }

    /// Reads every note file whole, keeps its header and changes nothing (R15). A folder whose `note.json` is missing,
    /// can't be read, is rejected or holds another `id` is counted in `unreadable` and left as it is (R5, R6); so is
    /// the notes folder itself when it can't be read, which is not the same as having no notes. Notes are newest first
    /// (R7).
    pub fn list(&self) -> Listing {
        self.list_until(|| false).expect("uninterrupted listing")
    }

    /// MCP R11: stop between files, without returning a partial listing.
    pub fn list_until(&self, cancelled: impl Fn() -> bool) -> Option<Listing> {
        let mut listing = Listing {
            notes: Vec::new(),
            unreadable: Vec::new(),
            folder_error: None,
        };
        let entries = match fs::read_dir(&self.root) {
            Ok(entries) => entries,
            Err(e) => {
                listing.unreadable.push(self.root.display().to_string());
                listing.folder_error = Some(e);
                return Some(listing);
            }
        };
        for entry in entries {
            if cancelled() {
                return None;
            }
            let entry = match entry {
                Ok(entry) => entry,
                Err(e) => {
                    listing.unreadable.push(e.to_string());
                    continue;
                }
            };
            if !entry.file_type().is_ok_and(|t| t.is_dir()) {
                continue;
            }
            let name = entry.file_name().to_string_lossy().into_owned();
            let bytes = fs::read(entry.path().join(FILE));
            match bytes.ok().and_then(|b| parse_note(&b).ok()) {
                Some(note) if note.id == name => listing.notes.push(note.header()),
                _ => listing.unreadable.push(name),
            }
        }
        if cancelled() {
            return None;
        }
        // Ids are decimal (R8): the longer one is the larger, and the later of two notes with one start.
        listing
            .notes
            .sort_by_key(|n| Reverse((n.start_ms, n.id.len(), n.id.clone())));
        listing.unreadable.sort();
        Some(listing)
    }

    /// Reads one note whole (R15). A file the reader rejects (R3), or that holds another note (R5), is `InvalidData`.
    pub fn load(&self, id: &str) -> io::Result<Note> {
        let bytes = fs::read(self.folder(id)?.join(FILE))?;
        let note =
            parse_note(&bytes).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e.0))?;
        if note.id != id {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!("the note file of {id} holds note {}", note.id),
            ));
        }
        Ok(note)
    }

    /// Writes the note into its folder, which `create` made. A note the reader would reject (R3) is refused with
    /// `InvalidData` and nothing is written: once a save succeeds the sweep may delete the audio, so the file must read back.
    pub fn save(&self, note: &Note) -> io::Result<()> {
        let path = self.folder(&note.id)?.join(FILE);
        let bytes = write_note(note);
        parse_note(&bytes).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e.0))?;
        write_atomic(&path, &bytes)
    }

    pub fn audio_path(&self, id: &str, kind: SourceKind) -> PathBuf {
        let file = match kind {
            SourceKind::Microphone => "mic.wav",
            SourceKind::System => "system.wav",
        };
        self.root.join(id).join(file)
    }

    /// Recording R31, R32: only regular files directly in a note folder are recorded audio.
    /// Neither a link at a source name nor a link in place of the note folder owns any audio.
    pub fn audio_entry(&self, id: &str, kind: SourceKind) -> io::Result<AudioEntry> {
        let folder = self.folder(id)?;
        // Most notes have no audio left. Only check the parent when there is a file.
        match fs::symlink_metadata(self.audio_path(id, kind)) {
            Ok(file) if file.is_file() && fs::symlink_metadata(folder)?.is_dir() => {
                Ok(AudioEntry::File(file.len()))
            }
            Ok(_) => Ok(AudioEntry::Other),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(AudioEntry::Missing),
            Err(e) => Err(e),
        }
    }

    /// Deletes both recorded files. Missing sources and other kinds of entries stay alone.
    pub fn delete_audio(&self, id: &str) -> io::Result<()> {
        let mut outcome = Ok(());
        for kind in [SourceKind::Microphone, SourceKind::System] {
            // One file that can't go does not keep the other.
            let removed = self.audio_entry(id, kind).and_then(|entry| match entry {
                AudioEntry::File(_) => missing_ok(fs::remove_file(self.audio_path(id, kind))),
                _ => Ok(()),
            });
            outcome = outcome.and(removed);
        }
        outcome
    }

    /// Summary R11: the note's summary file. A missing one is none; one this version cannot read is renamed to
    /// `summary.json.bad`, replacing an earlier one, and is none; one a newer version wrote is left as it is.
    pub fn load_summary(&self, id: &str) -> io::Result<Loaded> {
        self.load_side(id)
    }

    /// Summary R11 for a reader that changes nothing (mcp R7): the note's summary file, or none when it is missing,
    /// is one this version cannot read or one a newer version wrote; nothing is set aside.
    pub fn read_summary(&self, id: &str) -> io::Result<Option<SummaryFile>> {
        self.read_side(id)
    }

    /// Summary R10, R11: writes the note's summary file whole. A file the reader would reject, which the next read
    /// would set aside with every answer in it, and one a newer version wrote are never written: the save is refused
    /// with `InvalidData` and the earlier file stays.
    pub fn save_summary(&self, id: &str, file: &SummaryFile) -> io::Result<()> {
        self.save_side(id, file)
    }

    /// Summary R11 for a reader that changes nothing and must tell no file from one it cannot read (ask R2): the
    /// note's summary file, without setting anything aside.
    pub fn peek_summary(&self, id: &str) -> io::Result<Peeked<SummaryFile>> {
        self.peek_side(id)
    }

    /// People R2: the note's meeting file, read as the summary file is.
    pub fn load_meeting(&self, id: &str) -> io::Result<Loaded<MeetingFile>> {
        self.load_side(id)
    }

    /// Marks R1: the note's marks file, read as the summary file is: none when missing, one this version cannot read
    /// set aside, one a newer version wrote left alone.
    pub fn load_marks(&self, id: &str) -> io::Result<Loaded<MarksFile>> {
        self.load_side(id)
    }

    /// Marks R1: writes the note's marks file whole, refused as the summary file's save is.
    pub fn save_marks(&self, id: &str, file: &MarksFile) -> io::Result<()> {
        self.save_side(id, file)
    }

    /// Note R25: why the note's recording stopped by itself, for a reader that changes nothing: none when the file is
    /// missing, is one this version cannot read or one a newer version wrote; nothing is set aside.
    pub fn read_stop(&self, id: &str) -> io::Result<Option<StopFile>> {
        self.read_side(id)
    }

    /// Note R25: writes the note's stop file whole, refused as the summary file's save is.
    pub fn save_stop(&self, id: &str, file: &StopFile) -> io::Result<()> {
        self.save_side(id, file)
    }

    /// Note R29: where the note's recording lost sound, for a reader that changes nothing, as `read_stop` reads.
    pub fn read_losses(&self, id: &str) -> io::Result<Option<LossesFile>> {
        self.read_side(id)
    }

    /// Note R29: writes the note's losses file whole, refused as the summary file's save is.
    pub fn save_losses(&self, id: &str, file: &LossesFile) -> io::Result<()> {
        self.save_side(id, file)
    }

    /// Summary R27: the title Delia last wrote for the note, for a reader that changes nothing: none when the file is
    /// missing, is one this version cannot read or one a newer version wrote; nothing is set aside.
    pub fn read_title(&self, id: &str) -> io::Result<Option<TitleFile>> {
        self.read_side(id)
    }

    /// Summary R27: writes the note's title file whole, refused as the summary file's save is.
    pub fn save_title(&self, id: &str, file: &TitleFile) -> io::Result<()> {
        self.save_side(id, file)
    }

    /// People R2: the note's meeting file for a reader that changes nothing.
    pub fn read_meeting(&self, id: &str) -> io::Result<Option<MeetingFile>> {
        self.read_side(id)
    }

    /// People R2: the note's meeting file for a reader that changes nothing and must tell no file from one it cannot
    /// read (webhook R4).
    pub fn peek_meeting(&self, id: &str) -> io::Result<Peeked<MeetingFile>> {
        self.peek_side(id)
    }

    fn peek_side<T: Side>(&self, id: &str) -> io::Result<Peeked<T>> {
        let bytes = match fs::read(self.folder(id)?.join(T::FILE)) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Peeked::Missing),
            Err(e) => return Err(e),
        };
        if side_version(&bytes).is_some_and(|v| v > T::VERSION) {
            return Ok(Peeked::Unreadable);
        }
        Ok(T::parse(&bytes).map_or(Peeked::Unreadable, Peeked::File))
    }

    /// People R2: writes the note's meeting file whole, refused as the summary file's save is.
    pub fn save_meeting(&self, id: &str, file: &MeetingFile) -> io::Result<()> {
        self.save_side(id, file)
    }

    fn load_side<T: Side>(&self, id: &str) -> io::Result<Loaded<T>> {
        let path = self.folder(id)?.join(T::FILE);
        let bytes = match fs::read(&path) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Loaded::None),
            Err(e) => return Err(e),
        };
        if side_version(&bytes).is_some_and(|v| v > T::VERSION) {
            return Ok(Loaded::Newer);
        }
        match T::parse(&bytes) {
            Some(file) => Ok(Loaded::File(file)),
            None => {
                let mut bad = path.into_os_string();
                // The next save writes a whole new file whether or not this rename succeeds.
                let set_aside = bad.clone();
                bad.push(".bad");
                let _ = fs::rename(set_aside, bad);
                Ok(Loaded::None)
            }
        }
    }

    fn read_side<T: Side>(&self, id: &str) -> io::Result<Option<T>> {
        let bytes = match fs::read(self.folder(id)?.join(T::FILE)) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        if side_version(&bytes).is_some_and(|v| v > T::VERSION) {
            return Ok(None);
        }
        Ok(T::parse(&bytes))
    }

    fn save_side<T: Side + PartialEq>(&self, id: &str, file: &T) -> io::Result<()> {
        let bytes = file.write();
        if T::parse(&bytes).is_none() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!("{} would not read back", T::FILE),
            ));
        }
        if self.load_side::<T>(id)? == Loaded::Newer {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!("a newer version of Delia wrote {}", T::FILE),
            ));
        }
        write_atomic(&self.folder(id)?.join(T::FILE), &bytes)
    }

    /// Deletes the note's whole folder, as when a recording can't start; a folder that is already gone is fine.
    pub fn delete(&self, id: &str) -> io::Result<()> {
        missing_ok(fs::remove_dir_all(self.folder(id)?))
    }

    /// Note R17: the note's folder, for the move to the Recycle Bin; an id outside the note id pattern is refused.
    pub fn note_folder(&self, id: &str) -> io::Result<PathBuf> {
        self.folder(id)
    }

    /// A note's folder. An id outside the note id pattern is refused, so no call can reach outside `notes`.
    fn folder(&self, id: &str) -> io::Result<PathBuf> {
        if valid_id(id) {
            Ok(self.root.join(id))
        } else {
            Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("{id:?} is not a note id"),
            ))
        }
    }
}

/// What a read that changes nothing found of a side file: none, one this version reads, or one it cannot, broken or
/// written by a newer version.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Peeked<T> {
    Missing,
    File(T),
    Unreadable,
}

/// A file beside a note's own, with its own name and version: the summary file (summary R10) and the meeting file
/// (people R1), each read, set aside and written the same way.
pub trait Side: Sized {
    const FILE: &'static str;
    const VERSION: i64;
    /// The file as this version reads it; `None` when it is not valid.
    fn parse(bytes: &[u8]) -> Option<Self>;
    /// Its bytes as this version writes them.
    fn write(&self) -> Vec<u8>;
}

/// A side file's version, if it is a JSON object with an integer `version`.
fn side_version(bytes: &[u8]) -> Option<i64> {
    serde_json::from_slice::<serde_json::Value>(bytes)
        .ok()?
        .get("version")?
        .as_i64()
}

fn missing_ok(result: io::Result<()>) -> io::Result<()> {
    match result {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        other => other,
    }
}

#[cfg(test)]
mod tests {
    use super::{Listing, NoteStore};
    use crate::note_file::write_note;
    use crate::{DataDir, tests::TempDir};
    use delia_core::note::{
        Language, Line, Note, NoteStatus, SourceInfo, SourceKind, Speaker, VoicePrint,
    };
    use std::fs;
    use std::io;

    fn note(id: &str, start_ms: i64) -> Note {
        Note {
            id: id.to_string(),
            title: "Weekly sync".to_string(),
            start_ms,
            end_ms: None,
            start_local: "2025-11-03 10:00".to_string(),
            status: NoteStatus::Recording,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: vec![],
            speakers: vec![],
            lines: vec![],
        }
    }

    /// A store in a fresh temp folder, with one saved note per start time.
    fn store_with(tmp: &TempDir, starts: &[i64]) -> NoteStore {
        let store = NoteStore::at(tmp.path().join("notes")).unwrap();
        for &start in starts {
            let id = store.create(start).unwrap();
            store.save(&note(&id, start)).unwrap();
        }
        store
    }

    fn ids(listing: &Listing) -> Vec<&str> {
        listing.notes.iter().map(|n| n.id.as_str()).collect()
    }

    // spec: note R3
    #[test]
    fn a_note_the_reader_would_reject_is_not_saved() {
        let tmp = TempDir::new("notes-save-invalid");
        let store = store_with(&tmp, &[]);
        let id = store.create(1).unwrap();
        let folder = tmp.path().join("notes").join(&id);
        let mut good = note(&id, 1);
        good.sources = vec![SourceInfo {
            kind: SourceKind::Microphone,
            devices: vec![],
            received: true,
            peak_permille: 1000,
            warnings: vec![],
        }];
        good.speakers = vec![Speaker {
            id: "me".to_string(),
            name: "Me".to_string(),
            color: 0,
            is_me: true,
            voice_print: Some(VoicePrint {
                model: "m".to_string(),
                q15: vec![-32767, 32767],
            }),
        }];
        good.lines = vec![Line {
            id: "l1".to_string(),
            speaker: "me".to_string(),
            start_ms: 5,
            end_ms: 5,
            text: "Hi".to_string(),
        }];

        let breaks: [fn(&mut Note); 4] = [
            |n| n.sources[0].peak_permille = 1001,
            |n| n.speakers[0].voice_print.as_mut().unwrap().q15[0] = i16::MIN,
            |n| n.lines[0].speaker = "p9".to_string(),
            |n| n.lines[0].end_ms = 4,
        ];
        for (i, break_it) in breaks.iter().enumerate() {
            let mut bad = good.clone();
            break_it(&mut bad);
            let e = store.save(&bad).unwrap_err();
            assert_eq!(e.kind(), io::ErrorKind::InvalidData, "case {i}: {e}");
            assert_eq!(fs::read_dir(&folder).unwrap().count(), 0, "case {i}: wrote");
        }

        store.save(&good).unwrap();
        let saved = fs::read(folder.join("note.json")).unwrap();
        let mut bad = good.clone();
        bad.lines[0].end_ms = 4;
        assert!(store.save(&bad).is_err());
        assert_eq!(fs::read(folder.join("note.json")).unwrap(), saved);
        assert_eq!(fs::read_dir(&folder).unwrap().count(), 1);
    }

    // spec: note R5
    #[test]
    fn folder_name_must_equal_id() {
        let tmp = TempDir::new("notes-r5");
        let store = store_with(&tmp, &[7]);
        let elsewhere = tmp.path().join("notes").join("8");
        fs::create_dir(&elsewhere).unwrap();
        fs::write(elsewhere.join("note.json"), write_note(&note("7", 7))).unwrap();
        let listing = store.list();
        assert_eq!(ids(&listing), ["7"]);
        assert_eq!(listing.unreadable, ["8"]);
    }

    // spec: note R6
    #[test]
    fn unreadable_note_is_left_untouched_and_counted() {
        let tmp = TempDir::new("notes-r6");
        let store = store_with(&tmp, &[1]);
        let broken = tmp.path().join("notes").join("x");
        let newer = tmp.path().join("notes").join("9");
        let newer_bytes = String::from_utf8(write_note(&note("9", 9)))
            .unwrap()
            .replace("\"schemaVersion\": 4,", "\"schemaVersion\": 5,");
        assert!(newer_bytes.contains("\"schemaVersion\": 5,"));
        for (dir, bytes) in [(&broken, "{"), (&newer, newer_bytes.as_str())] {
            fs::create_dir(dir).unwrap();
            fs::write(dir.join("note.json"), bytes).unwrap();
        }
        let empty = tmp.path().join("notes").join("y");
        fs::create_dir(&empty).unwrap();

        let listing = store.list();
        assert_eq!(ids(&listing), ["1"]);
        assert_eq!(listing.unreadable, ["9", "x", "y"]);
        assert_eq!(fs::read_dir(&empty).unwrap().count(), 0, "nothing written");
        for (dir, bytes) in [(&broken, "{"), (&newer, newer_bytes.as_str())] {
            assert_eq!(fs::read_to_string(dir.join("note.json")).unwrap(), bytes);
            assert_eq!(
                fs::read_dir(dir).unwrap().count(),
                1,
                "nothing added or moved"
            );
        }
    }

    // spec: note R10
    #[test]
    fn a_version_1_note_loads_unchanged_and_is_saved_as_version_4() {
        let tmp = TempDir::new("notes-r10");
        let store = store_with(&tmp, &[]);
        let id = store.create(4).unwrap();
        let file = tmp.path().join("notes").join(&id).join("note.json");
        let v1 = String::from_utf8(write_note(&note(&id, 4)))
            .unwrap()
            .replace("\"schemaVersion\": 4,", "\"schemaVersion\": 1,")
            .replace("  \"myNotes\": \"\",\n", "")
            .replace("  \"edited\": false,\n", "");
        assert!(!v1.contains("myNotes"));
        fs::write(&file, &v1).unwrap();

        assert_eq!(
            store.load(&id).unwrap(),
            note(&id, 4),
            "read with empty My notes"
        );
        assert_eq!(store.list().notes, [note(&id, 4).header()]);
        assert_eq!(
            fs::read_to_string(&file).unwrap(),
            v1,
            "loading writes nothing"
        );

        let mut typed = note(&id, 4);
        typed.my_notes = "Заметка 😀".to_string();
        store.save(&typed).unwrap();
        let saved = fs::read_to_string(&file).unwrap();
        assert!(saved.contains("\"schemaVersion\": 4,"), "{saved}");
        assert_eq!(store.load(&id).unwrap(), typed);
    }

    // spec: note R5 R15
    #[test]
    fn a_note_is_listed_by_its_header_and_loaded_whole() {
        let tmp = TempDir::new("notes-load");
        let store = store_with(&tmp, &[]);
        let id = store.create(4).unwrap();
        let mut whole = note(&id, 4);
        whole.status = NoteStatus::Ready;
        whole.my_notes = "Agenda".to_string();
        whole.speakers = vec![Speaker {
            id: "me".to_string(),
            name: "Me".to_string(),
            color: 0,
            is_me: true,
            voice_print: None,
        }];
        whole.lines = vec![Line {
            id: "l1".to_string(),
            speaker: "me".to_string(),
            start_ms: 0,
            end_ms: 900,
            text: "Привет".to_string(),
        }];
        store.save(&whole).unwrap();
        assert_eq!(store.list().notes, [whole.header()]);
        assert_eq!(store.load(&id).unwrap(), whole);

        let elsewhere = tmp.path().join("notes").join("8");
        fs::create_dir(&elsewhere).unwrap();
        fs::write(elsewhere.join("note.json"), write_note(&note("7", 7))).unwrap();
        let kind = |id: &str| store.load(id).unwrap_err().kind();
        assert_eq!(kind("8"), io::ErrorKind::InvalidData, "another note's file");
        assert_eq!(kind("9"), io::ErrorKind::NotFound);
        assert_eq!(kind("../8"), io::ErrorKind::InvalidInput);
    }

    // spec: note R7
    #[test]
    fn listing_is_newest_first() {
        let tmp = TempDir::new("notes-r7");
        let store = store_with(&tmp, &[2, 100, 30]);
        let listing = store.list();
        assert_eq!(ids(&listing), ["100", "30", "2"]);
        assert!(listing.unreadable.is_empty());
    }

    // spec: mcp R11
    #[test]
    fn cancellation_stops_a_scan_between_entries_without_returning_a_partial_list() {
        let tmp = TempDir::new("mcp-r11-list");
        let store = store_with(&tmp, &[1, 2, 3, 4]);
        let checked = std::cell::Cell::new(0);
        let result = store.list_until(|| {
            checked.set(checked.get() + 1);
            checked.get() == 2
        });
        assert!(result.is_none());
        assert_eq!(checked.get(), 2);
        assert_eq!(ids(&store.list()), ["4", "3", "2", "1"]);
    }

    // spec: note R7
    #[test]
    fn notes_with_the_same_start_list_the_later_id_first() {
        let tmp = TempDir::new("notes-r7-ties");
        let store = store_with(&tmp, &[9, 9, 9, 3]);
        assert_eq!(ids(&store.list()), ["11", "10", "9", "3"]);
    }

    // spec: note R5
    #[test]
    fn a_notes_folder_that_cannot_be_read_is_not_an_empty_list() {
        let tmp = TempDir::new("notes-unreadable-root");
        let store = store_with(&tmp, &[1]);
        let root = tmp.path().join("notes");
        fs::remove_dir_all(&root).unwrap();
        fs::write(&root, b"not a folder").unwrap();
        let listing = store.list();
        assert!(listing.notes.is_empty());
        assert_eq!(
            listing.unreadable.len(),
            1,
            "the user is told something could not be opened"
        );
    }

    // spec: note R8
    #[test]
    fn new_note_id_is_start_ms_and_skips_taken() {
        let tmp = TempDir::new("notes-r8");
        let data = DataDir::at(tmp.path().join("data")).unwrap();
        let store = NoteStore::open(&data).unwrap();
        assert_eq!(store.create(5).unwrap(), "5");
        assert_eq!(store.create(5).unwrap(), "6");
        let notes = data.root().join("notes");
        assert!(notes.join("5").is_dir() && notes.join("6").is_dir());
    }

    // spec: import R3
    #[test]
    fn an_import_cut_short_is_no_note_and_is_gone_at_the_next_launch() {
        let tmp = TempDir::new("notes-import");
        let data = DataDir::at(tmp.path().join("data")).unwrap();
        let store = NoteStore::open(&data).unwrap();
        let temp = store.import_temp().unwrap();
        assert_eq!(temp.parent(), Some(store.root()));
        fs::write(&temp, b"RIFF").unwrap();
        let listing = store.list();
        assert!(listing.notes.is_empty() && listing.unreadable.is_empty());
        drop(store);
        NoteStore::open(&data).unwrap();
        assert!(!temp.exists());
    }

    #[test]
    fn delete_audio_removes_both_and_tolerates_missing() {
        let tmp = TempDir::new("notes-audio");
        let store = store_with(&tmp, &[1]);
        let folder = tmp.path().join("notes").join("1");
        let mic = store.audio_path("1", SourceKind::Microphone);
        let system = store.audio_path("1", SourceKind::System);
        assert_eq!(mic, folder.join("mic.wav"));
        assert_eq!(system, folder.join("system.wav"));
        fs::write(&mic, b"RIFF").unwrap();
        fs::write(&system, b"RIFF").unwrap();

        store.delete_audio("1").unwrap();
        assert!(!mic.exists() && !system.exists());
        assert!(folder.join("note.json").is_file(), "the note stays");
        store.delete_audio("1").unwrap();
        fs::write(&system, b"RIFF").unwrap();
        store.delete_audio("1").unwrap();
        assert!(!system.exists());
    }

    // spec: recording R31. A directory with a source's name is not itself a recording.
    #[test]
    fn deleting_audio_skips_a_folder_with_a_source_name() {
        let tmp = TempDir::new("audio-directory");
        let store = store_with(&tmp, &[1]);
        let mic = store.audio_path("1", SourceKind::Microphone);
        let system = store.audio_path("1", SourceKind::System);
        fs::create_dir(&mic).unwrap();
        fs::write(mic.join("kept"), b"test").unwrap();
        fs::write(&system, b"RIFF").unwrap();
        store.delete_audio("1").unwrap();
        assert_eq!(fs::read(mic.join("kept")).unwrap(), b"test");
        assert!(!system.exists());
    }

    // spec: recording R31. A link has no recording of its own, even when its target is a WAV.
    #[cfg(unix)]
    #[test]
    fn deleting_audio_leaves_a_link_and_its_target() {
        let tmp = TempDir::new("audio-link");
        let store = store_with(&tmp, &[1, 2]);
        let path = store.audio_path("1", SourceKind::System);
        let target = store.audio_path("2", SourceKind::System);
        fs::write(&target, b"RIFF").unwrap();
        std::os::unix::fs::symlink(&target, &path).unwrap();
        store.delete_audio("1").unwrap();
        assert!(path.is_symlink());
        assert_eq!(fs::read(target).unwrap(), b"RIFF");
    }

    // spec: recording R31. A note's directory can change between listing it and sweeping it.
    #[cfg(unix)]
    #[test]
    fn deleting_audio_skips_a_note_folder_replaced_with_a_link() {
        let tmp = TempDir::new("audio-note-link");
        let store = store_with(&tmp, &[1]);
        let target = store.audio_path("1", SourceKind::Microphone);
        fs::write(&target, b"RIFF").unwrap();
        std::os::unix::fs::symlink(store.root().join("1"), store.root().join("2")).unwrap();
        store.delete_audio("2").unwrap();
        assert_eq!(fs::read(target).unwrap(), b"RIFF");
    }

    #[test]
    fn delete_removes_the_folder_tolerates_missing_and_refuses_a_bad_id() {
        let tmp = TempDir::new("notes-delete");
        let store = store_with(&tmp, &[1, 2]);
        fs::write(store.audio_path("1", SourceKind::Microphone), b"RIFF").unwrap();
        store.delete("1").unwrap();
        assert!(!tmp.path().join("notes").join("1").exists());
        store.delete("1").unwrap();
        for bad in ["", ".", "..", "../2", "2/..", "A"] {
            assert!(store.delete(bad).is_err(), "{bad:?}");
            assert!(store.delete_audio(bad).is_err(), "{bad:?}");
            assert!(store.save(&note(bad, 2)).is_err(), "{bad:?}");
        }
        assert_eq!(ids(&store.list()), ["2"]);
    }
}

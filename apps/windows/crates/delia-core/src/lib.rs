//! The pure rules of Delia's Windows app: no I/O, no clock, no OS calls; and `log`, the one writer of `delia.log`.

pub mod ask;
pub mod calendar;
pub mod collections;
pub mod cut;
pub mod detection;
pub mod fillers;
pub mod ics;
pub mod import;
pub mod insights;
pub mod log;
pub mod markdown;
pub mod mascot;
pub mod note;
pub mod pipeline;
pub mod playback;
pub mod quiet;
pub mod retention;
pub mod search;
pub mod setup;
pub mod shortcut;
pub mod summary;
pub mod text;
pub mod transcript;
pub mod version;
pub mod vocabulary;
pub mod voice;

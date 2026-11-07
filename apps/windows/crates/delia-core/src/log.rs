// Spec: docs/architecture/privacy.md
//! The one way the Windows app writes `delia.log`: a fixed event text and safe fields only, that is error codes,
//! warning kinds, counts and durations. A path, a device name, a note's title or text and an error's own text are
//! strings made at run time, which no field takes, so none of them can reach the log. Every other write to the error
//! output is refused by the workspace's `clippy::print_stderr` lint.

use std::fmt::Write;
use std::time::Duration;

/// A value the log may hold. Only this module says which types are, so a new one is a change to this file.
pub trait Field: sealed::Sealed {
    fn write(&self, line: &mut String);
}

mod sealed {
    pub trait Sealed {}
}

macro_rules! numbers {
    ($($t:ty),*) => {$(
        impl sealed::Sealed for $t {}
        impl Field for $t {
            fn write(&self, line: &mut String) {
                let _ = write!(line, "{self}");
            }
        }
    )*};
}

numbers!(u8, u16, u32, u64, usize, i32, i64, bool);

/// A code or a kind written in the source, such as `"microphone"` or a warning's name.
impl sealed::Sealed for &'static str {}
impl Field for &'static str {
    fn write(&self, line: &mut String) {
        line.push_str(self);
    }
}

/// In milliseconds.
impl sealed::Sealed for Duration {}
impl Field for Duration {
    fn write(&self, line: &mut String) {
        let _ = write!(line, "{} ms", self.as_millis());
    }
}

/// Its kind and its OS error code, never its text: Windows words it in the user's language, and an error Delia makes
/// can name a file.
impl sealed::Sealed for std::io::Error {}
impl Field for std::io::Error {
    fn write(&self, line: &mut String) {
        let _ = write!(line, "{:?}", self.kind());
        if let Some(code) = self.raw_os_error() {
            let _ = write!(line, " (OS error {code})");
        }
    }
}

/// `event`, then each field as `name=value`.
pub fn line(event: &'static str, fields: &[(&'static str, &dyn Field)]) -> String {
    let mut line = String::from(event);
    for (i, (name, value)) in fields.iter().enumerate() {
        line.push_str(if i == 0 { ": " } else { ", " });
        line.push_str(name);
        line.push('=');
        value.write(&mut line);
    }
    line
}

/// Writes one line to the error output, which the shell points at `delia.log`.
#[allow(clippy::print_stderr)]
pub fn log(event: &'static str, fields: &[(&'static str, &dyn Field)]) {
    eprintln!("{}", line(event, fields));
}

#[cfg(test)]
mod tests {
    use super::line;
    use std::io::{Error, ErrorKind};
    use std::time::Duration;

    // docs/architecture/privacy.md, Logging
    #[test]
    fn a_log_line_holds_codes_kinds_counts_and_durations_and_never_an_errors_text() {
        assert_eq!(line("could not start", &[]), "could not start");
        let named = Error::new(
            ErrorKind::PermissionDenied,
            r"C:\Users\someone\AppData\Local\cloud.lazarev.delia\notes\1762070400000\mic.wav",
        );
        assert_eq!(
            line(
                "could not write the recording",
                &[("source", &"microphone"), ("error", &named)]
            ),
            "could not write the recording: source=microphone, error=PermissionDenied"
        );
        let os = Error::from_raw_os_error(32);
        let text = line("could not save a note", &[("error", &os)]);
        assert_eq!(
            text,
            format!("could not save a note: error={:?} (OS error 32)", os.kind())
        );
        assert!(!text.contains(&os.to_string()), "{text}");
        assert_eq!(
            line(
                "chunk past the end of its WAV",
                &[("chunk", &7usize), ("waited", &Duration::from_millis(1500))]
            ),
            "chunk past the end of its WAV: chunk=7, waited=1500 ms"
        );
    }
}

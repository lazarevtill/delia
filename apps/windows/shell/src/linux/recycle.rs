// Spec: docs/specs/note.md R17.
//! The desktop trash, through its portal inside Flatpak; never delete as a fallback.
use gio::prelude::*;
use std::{io, path::Path};

pub(crate) fn recycle(path: &Path, _owner: isize) -> io::Result<()> {
    if crate::system::flatpak() {
        use std::os::unix::fs::OpenOptionsExt;
        // The portal accepts O_PATH for directories and verifies write access in the caller's
        // namespace. An ordinary directory descriptor cannot be opened read/write on Linux.
        let mut options = std::fs::OpenOptions::new();
        options.read(true);
        if path.is_dir() {
            options.custom_flags(libc::O_PATH | libc::O_CLOEXEC);
        } else {
            options.write(true);
        }
        let file = options.open(path)?;
        zbus::block_on(ashpd::desktop::trash::trash_file(&file))
            .map_err(|_| io::Error::other("desktop trash unavailable"))
    } else {
        gio::File::for_path(path)
            .trash(None::<&gio::Cancellable>)
            .map_err(|_| io::Error::other("desktop trash unavailable"))
    }
}

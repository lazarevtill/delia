//! The Windows `net` module (design 6.2, 6.3): the one HTTP client and the model download helper, the only code that
//! goes on the network. It fetches the model files of `shared/config/models.json`, and holds the wire rules of the
//! summary engines (`summary`).

pub mod calendar;
mod download;
#[cfg(any(windows, test))]
mod engine_socket;
pub mod google;
pub mod link;
mod manifest;
pub mod summary;
pub mod update;
pub mod webhook;

pub use download::{
    Http, NetError, download_file, download_file_until, host_allowed, install_set,
    install_set_until, next_hop, sha256_of,
};
pub use manifest::{ModelFile, manifest, set_files, set_installed};

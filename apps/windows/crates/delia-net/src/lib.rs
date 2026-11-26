//! The Windows `net` module (design 6.2, 6.3): the one HTTP client and the model download helper, the only code that
//! goes on the network. It fetches the model files of `shared/config/models.json`, and holds the wire rules of the
//! summary engines (`summary`).

pub mod calendar;
mod download;
pub mod google;
pub mod link;
mod manifest;
pub mod summary;
pub mod webhook;

pub use download::{Http, NetError, download_file, host_allowed, install_set, next_hop};
pub use manifest::{ModelFile, manifest, set_files, set_installed};

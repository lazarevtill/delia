//! The Windows `net` module (design 6.2, 6.3): the one HTTP client and the model download helper, the only code that
//! goes on the network. It fetches the model files of `shared/config/models.json` and nothing else.

mod download;
mod manifest;

pub use download::{Http, NetError, download_file, host_allowed, install_set, next_hop};
pub use manifest::{ModelFile, manifest, set_files, set_installed};

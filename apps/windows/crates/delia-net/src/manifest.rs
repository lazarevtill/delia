// Spec: docs/specs/models.md
//! The model manifest, `shared/config/models.json`: every model file Delia downloads, with its pinned URL, size,
//! sha256, license and allowed redirect hosts, and whether a model set is installed (R6).

use serde::Deserialize;
use std::path::Path;
use std::sync::LazyLock;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ModelFile {
    /// `<set>/<file>`: the file lives in `models/<set>/<file>`.
    pub name: String,
    pub url: String,
    pub sha256: String,
    pub size: u64,
    pub license: String,
    /// The original model, its authors and how this file was made from it, as `NOTICE.md` credits it.
    pub origin: String,
    pub allowed_redirect_hosts: Vec<String>,
}

impl ModelFile {
    pub fn set(&self) -> &str {
        self.name.split_once('/').map_or("", |(set, _)| set)
    }

    pub fn file(&self) -> &str {
        self.name
            .split_once('/')
            .map_or(&self.name, |(_, file)| file)
    }
}

static MANIFEST: LazyLock<Vec<ModelFile>> = LazyLock::new(|| {
    serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/models.json"
    )))
    .expect("shared/config/models.json is valid; a test checks every row")
});

pub fn manifest() -> &'static [ModelFile] {
    &MANIFEST
}

pub fn set_files(set: &str) -> Vec<&'static ModelFile> {
    manifest().iter().filter(|f| f.set() == set).collect()
}

/// R6: every file of the set is in `models_dir/<set>/` with its manifest size. A set with no rows is not installed.
pub fn set_installed(models_dir: &Path, set: &str) -> bool {
    let files = set_files(set);
    !files.is_empty()
        && files.iter().all(|f| {
            std::fs::metadata(models_dir.join(set).join(f.file()))
                .is_ok_and(|m| m.is_file() && m.len() == f.size)
        })
}

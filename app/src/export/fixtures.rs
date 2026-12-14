//! Optional, read-only external test data. Keep exported databases outside the app.
//! An explicitly configured directory must be usable, even on a clean machine.
use std::path::PathBuf;

pub(super) const DEMO: &str = "Holzhaus__rekordcrate/data/complete_export/demo_tracks/PIONEER";
pub(super) const DEMO_DB: &str =
    "Holzhaus__rekordcrate/data/complete_export/demo_tracks/PIONEER/rekordbox/export.pdb";
pub(super) const MANY_DB: &str = "Holzhaus__rekordcrate/data/pdb/num_rows/export.pdb";
pub(super) const OTHER_DB: &str = "fragmede__rekordbox-pdb/tests/data/bigger-export.pdb";
pub(super) const ANALYSES: [&str; 2] = ["P016/0000875E/ANLZ0000", "P053/0001D21F/ANLZ0000"];

pub(super) fn root() -> Option<PathBuf> {
    if let Some(value) = std::env::var_os("PREPDECK_FORMAT_ORACLES") {
        let path = PathBuf::from(value);
        assert!(
            path.is_dir(),
            "missing PREPDECK_FORMAT_ORACLES directory {}",
            path.display()
        );
        return Some(path);
    }
    let local = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../checks/fixtures/format-oracles");
    if local.is_dir() {
        return Some(local);
    }
    let old = dirs::home_dir()?.join("Developer/rekordbox-rea/analysis/format-oracles");
    if old.is_dir() {
        return Some(old);
    }
    eprintln!(
        "External USB comparison skipped. Set PREPDECK_FORMAT_ORACLES to load reference exports."
    );
    None
}

pub(super) fn read(relative: &str) -> Option<Vec<u8>> {
    let path = root()?.join(relative);
    Some(std::fs::read(&path).unwrap_or_else(|e| panic!("cannot read {}: {e}", path.display())))
}

pub(super) fn pairs() -> String {
    if let Some(p) = std::env::var_os("PREPDECK_ANLZ_PAIRS") {
        return std::fs::read_to_string(p).expect("read PREPDECK_ANLZ_PAIRS");
    }
    std::fs::read_to_string(
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../oracle/anlzpairs.tsv"),
    )
    .unwrap_or_default()
}

/// Run explicitly to establish that the real-file assertions have all their inputs.
/// The regular suite also works in the public, source-only checkout.
#[test]
#[ignore = "requires the external USB exports"]
fn complete_reference_exports() {
    root().expect("set PREPDECK_FORMAT_ORACLES");
    for path in [DEMO_DB, MANY_DB, OTHER_DB] {
        let db = super::pdb::Database::parse(read(path).unwrap()).unwrap();
        let count = db.rows(0).len();
        assert!(count > 0, "{path} contains no tracks");
        eprintln!("{path} has {count} tracks");
    }
    for f in [
        "MYSETTING.DAT",
        "MYSETTING2.DAT",
        "DEVSETTING.DAT",
        "DJMMYSETTING.DAT",
        "rekordbox/exportExt.pdb",
    ] {
        assert!(
            !read(&format!("{DEMO}/{f}")).unwrap().is_empty(),
            "empty {f}"
        );
    }
    for id in ANALYSES {
        for ext in ["DAT", "EXT"] {
            let file = read(&format!("{DEMO}/USBANLZ/{id}.{ext}")).unwrap();
            super::anlz::validate(&file).unwrap();
        }
    }
}

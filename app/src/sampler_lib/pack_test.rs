//! Only synthetic files in private temporary directories are used here.
use super::*;
use std::io::Write;

fn archive(dir: &Path, xml: &str, entries: &[(&str, &[u8])]) -> PathBuf {
    let path = dir.join("Pack.spp");
    let mut zip = zip::ZipWriter::new(std::fs::File::create_new(&path).unwrap());
    let options = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
    zip.start_file("sampler_pack.xml", options).unwrap();
    zip.write_all(xml.as_bytes()).unwrap();
    for (name, bytes) in entries {
        zip.start_file(*name, options).unwrap();
        zip.write_all(bytes).unwrap();
    }
    zip.finish().unwrap();
    path
}

const KIT: &str = r#"<SAMPLER_PACK><TRACKS>
    <TRACK id="1" location="Kit/One.wav" mode="1" bpm="123.00"/>
    <TRACK id="2" location="Kit/Two.wav" mode="1" bpm="125.00"/>
    </TRACKS><LISTS><LIST name="Samples" attr="3"><LIST name="Kit" attr="2">
    <TRACK key="2"/><TRACK key="1"/></LIST></LIST></LISTS></SAMPLER_PACK>"#;

#[test]
fn repairing_a_partial_kit_never_replaces_existing_audio() {
    let base = tempfile::tempdir().unwrap();
    let archive = archive(base.path(), KIT, &[
        ("Kit/One.wav", b"old version"),
        ("Kit/Two.wav", b"second"),
        ("Kit/NotInTheList.wav", b"not part of the kit"),
    ]);
    let dest = base.path().join("PRESET");
    std::fs::create_dir_all(dest.join("Kit")).unwrap();
    std::fs::write(dest.join("Kit/One.wav"), b"my edit").unwrap();
    let got = crate::groove::import_factory(&archive, &dest).unwrap();
    assert_eq!(std::fs::read(dest.join("Kit/One.wav")).unwrap(), b"my edit");
    assert_eq!(std::fs::read(dest.join("Kit/Two.wav")).unwrap(), b"second");
    assert!(!dest.join("Kit/NotInTheList.wav").exists());
    assert_eq!(got.len(), 2);
}

#[test]
#[cfg(unix)]
fn a_link_cannot_redirect_sample_writes() {
    let base = tempfile::tempdir().unwrap();
    let archive = archive(base.path(), KIT, &[
        ("Kit/One.wav", b"first"),
        ("Kit/Two.wav", b"second"),
    ]);
    let dest = base.path().join("PRESET");
    let neighbour = base.path().join("Neighbour");
    std::fs::create_dir(&dest).unwrap();
    std::fs::create_dir(&neighbour).unwrap();
    std::os::unix::fs::symlink(&neighbour, dest.join("Kit")).unwrap();
    let result = crate::groove::import_factory(&archive, &dest);
    assert!(std::fs::read_dir(&neighbour).unwrap().next().is_none());
    assert!(result.is_err());
}

#[test]
fn a_track_reference_is_confined_to_its_own_pack() {
    let base = tempfile::tempdir().unwrap();
    std::fs::write(base.path().join("original.wav"), b"original").unwrap();
    let xml = KIT.replace("Kit/One.wav", "../original.wav");
    let archive = archive(base.path(), &xml, &[("Kit/Two.wav", b"two")]);
    let db = Connection::open_in_memory().unwrap();
    ensure(&db).unwrap();
    if let Ok((dir, pack)) = unpack(&archive, base.path()) {
        register_pack(&db, &dir, &pack).unwrap();
        let rows = all_samples(&db).unwrap();
        assert!(rows.iter().all(|r| r.name == "Two"));
    }
    assert_eq!(std::fs::read(base.path().join("original.wav")).unwrap(), b"original");
}

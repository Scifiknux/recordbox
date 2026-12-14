//! Only synthetic files in private temporary directories are used here.
use super::*;
use std::io::Write;

fn archive(dir: &Path, xml: &str, entries: &[(&str, &[u8])]) -> PathBuf {
    let path = dir.join("Pack.spp");
    let mut zip = zip::ZipWriter::new(std::fs::File::create_new(&path).unwrap());
    let options =
        zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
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
    let archive = archive(
        base.path(),
        KIT,
        &[
            ("Kit/One.wav", b"old version"),
            ("Kit/Two.wav", b"second"),
            ("Kit/NotInTheList.wav", b"not part of the kit"),
        ],
    );
    let dest = base.path().join("PRESET");
    std::fs::create_dir_all(dest.join("Kit")).unwrap();
    std::fs::write(dest.join("Kit/One.wav"), b"my edit").unwrap();
    let got = super::archive::factory(&archive, &dest).unwrap();
    assert_eq!(std::fs::read(dest.join("Kit/One.wav")).unwrap(), b"my edit");
    assert_eq!(std::fs::read(dest.join("Kit/Two.wav")).unwrap(), b"second");
    assert!(!dest.join("Kit/NotInTheList.wav").exists());
    assert_eq!(got.tracks.len(), 2);
}

#[test]
#[cfg(unix)]
fn a_link_cannot_redirect_sample_writes() {
    let base = tempfile::tempdir().unwrap();
    let archive = archive(
        base.path(),
        KIT,
        &[("Kit/One.wav", b"first"), ("Kit/Two.wav", b"second")],
    );
    let dest = base.path().join("PRESET");
    let neighbour = base.path().join("Neighbour");
    std::fs::create_dir(&dest).unwrap();
    std::fs::create_dir(&neighbour).unwrap();
    std::os::unix::fs::symlink(&neighbour, dest.join("Kit")).unwrap();
    let result = super::archive::factory(&archive, &dest);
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
    assert_eq!(
        std::fs::read(base.path().join("original.wav")).unwrap(),
        b"original"
    );
}

#[test]
fn pack_reader_accepts_stored_fixed_and_dynamic_deflate_blocks() {
    // Wrap the original raw DEFLATE fixtures in a one-file ZIP with
    // the CRC computed from the expected bytes. Exercise the same
    // decompressor and EOF checks as the importer.
    fn stream(input: &[u8], clear: &[u8]) -> Option<Vec<u8>> {
        use std::io::{Cursor, Read};
        let mut w = zip::ZipWriter::new(Cursor::new(Vec::new()));
        let opts = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);
        w.start_file("data", opts).unwrap();
        w.write_all(clear).unwrap();
        let mut b = w.finish().unwrap().into_inner();
        let end = b.len() - 22;
        let central = u32::from_le_bytes(b[end + 16..end + 20].try_into().unwrap()) as usize;
        let start = central - clear.len();
        for (method, len) in [(8, 18), (central + 10, central + 20)] {
            b[method..method + 2].copy_from_slice(&8u16.to_le_bytes());
            b[len..len + 4].copy_from_slice(&(input.len() as u32).to_le_bytes());
        }
        b[end + 16..end + 20].copy_from_slice(&((start + input.len()) as u32).to_le_bytes());
        b.splice(start..central, input.iter().copied());
        let mut zip = zip::ZipArchive::new(Cursor::new(b)).ok()?;
        let mut buf = vec![];
        zip.by_name("data").ok()?.read_to_end(&mut buf).ok()?;
        Some(buf)
    }
    assert_eq!(
        stream(
            &[1, 12, 0, 243, 255, 115, 116, 111, 114, 101, 100, 32, 98, 108, 111, 99, 107],
            b"stored block"
        )
        .as_deref(),
        Some(&b"stored block"[..])
    );
    let fixed = [
        43u8, 74, 77, 206, 47, 74, 73, 202, 175, 80, 40, 78, 204, 45, 200, 73, 45, 194, 160, 115,
        50, 139, 75, 144, 8, 3, 67, 35, 99, 19, 83, 51, 115, 11, 203, 162, 1, 209, 10, 0,
    ];
    let want = b"recordbox sampler sampler sampler list list list 0123456789".repeat(3);
    assert_eq!(stream(&fixed, &want).unwrap(), want);
    let dynamic = [
        37u8, 142, 1, 138, 69, 49, 8, 3, 207, 26, 104, 160, 66, 81, 208, 188, 251, 111, 252, 91,
        74, 177, 58, 38, 121, 67, 138, 160, 170, 79, 158, 147, 82, 10, 95, 85, 112, 248, 97, 192,
        59, 12, 241, 190, 40, 25, 5, 192, 224, 17, 184, 231, 76, 1, 226, 71, 38, 219, 19, 214, 131,
        151, 100, 196, 100, 46, 33, 68, 139, 237, 218, 66, 197, 180, 150, 79, 237, 131, 82, 129,
        93, 46, 6, 120, 135, 53, 101, 179, 161, 180, 13, 48, 215, 69, 17, 142, 228, 132, 247, 110,
        82, 255, 209, 121, 213, 30, 23, 101, 51, 89, 149, 99, 196, 183, 169, 31, 28, 95, 253, 155,
        180, 234, 188, 116, 158, 221, 212, 133, 23, 214, 160, 76, 174, 118, 185, 29, 252, 3,
    ];
    let sym = b"eeeeeeeeeeeettttttaaaaaooooiinnsshrdlu";
    let mut x: u64 = 12345;
    let want: Vec<u8> = (0..260)
        .map(|_| {
            x = (x * 1103515245 + 12345) & 0x7fffffff;
            sym[((x >> 16) % sym.len() as u64) as usize]
        })
        .collect();
    assert_eq!(stream(&dynamic, &want).unwrap(), want);
    // Cut short or damaged: no result, no panic.
    assert!(stream(&dynamic[..60], &want).is_none());
    assert!(stream(&[7, 0, 0], &want).is_none());
}

#[test]
fn reference_grid_follows_the_right_sample_into_the_collection() {
    use crate::groove::kits;
    use crate::model::{Beat, Waveform};
    let base = tempfile::tempdir().unwrap();
    let a = base.path().join("fake.wav");
    crate::demo::write_wav(&a, 44_100, &vec![0.; 2 * 44_100 * 2]).unwrap();
    let wav = std::fs::read(&a).unwrap();
    let beats = [0.037, 0.518, 0.998, 1.478, 1.959]
        .into_iter()
        .enumerate()
        .map(|(index, time)| Beat {
            index,
            time,
            bpm: 125.0,
            beat: (index % 4) as u8 + 1,
        })
        .collect::<Vec<_>>();
    let files = crate::export::anlz::build(
        "/Contents/fake.wav",
        &beats,
        &Waveform::default(),
        &[],
        88200,
        44100,
    );
    let xml = KIT
        .replace(
            "name=\"Samples\"",
            "name=\"GROOVE CIRCUIT FACTORY SAMPLES PACK\"",
        )
        .replace("name=\"Kit\"", "name=\"Bass Music Kit\"");
    let packfile = archive(
        base.path(),
        &xml,
        &[
            ("Kit/One.wav", &wav),
            ("Kit/Two.wav", &wav),
            ("Anlz/00002.DAT", &files.dat),
        ],
    );
    let dir = base.path().join("Preset");
    let pack = super::archive::factory(&packfile, &dir).unwrap();
    assert!(!dir.join("Anlz").exists());
    assert!(!dir.join("sampler_pack.xml").exists());
    let library = base.path().join("library.db");
    let db = crate::db::Db::open(&library).unwrap();
    let id = register_pack(&db.conn, &dir, &pack).unwrap();
    let same = super::archive::factory(&packfile, &dir).unwrap();
    assert_eq!(register_pack(&db.conn, &dir, &same).unwrap(), id);
    assert_eq!(lists(&db.conn).unwrap().len(), 2);
    drop(db);
    let db = crate::db::Db::open(&library).unwrap();
    let lid = kits::downloaded_id(&db.conn, "Bass Music Kit").unwrap();
    assert!(kits::downloaded_id(&db.conn, "Hard Groove Kit").is_none());
    let slots = kits::list_slots(&db.conn, lid).unwrap();
    let first = slots[0].as_ref().unwrap();
    assert_eq!(
        (first.name.as_str(), first.bpm, first.first_beat),
        ("Two", 125.0, 0.037)
    );
    let second = slots[1].as_ref().unwrap();
    assert_eq!((second.name.as_str(), second.first_beat), ("One", 0.));
    assert!(slots[2].is_none());
    let path = Path::new(&first.url);
    let t = crate::importer::read_track(path);
    let id = pack_grid::insert_imported(&db, t).unwrap();
    let grid = db.grid(id).unwrap();
    assert_eq!(db.track(id).unwrap().bpm, 125.);
    assert_eq!(grid.listed.len(), beats.len());
    for (i, b) in beats.iter().enumerate() {
        assert_eq!(grid.listed[i], (b.time, b.bpm, b.beat));
    }
    assert!(pack_grid::for_analysis(&db, id, &first.url).is_some());
    let mut edit = grid.clone();
    edit.anchors[0].time += 0.050;
    db.save_grid(id, &edit).unwrap();
    assert!(pack_grid::for_analysis(&db, id, &first.url).is_none());
    db.save_grid(id, &grid).unwrap();
    // An edit of this test-only WAV must not inherit the previous grid.
    std::fs::write(path, b"replacement").unwrap();
    assert!(pack_grid::for_path(&db.conn, &first.url).unwrap().is_none());
    let replacement = super::archive::factory(&packfile, &dir).unwrap();
    assert!(!replacement.grids.contains_key(&2));
    assert_eq!(std::fs::read(path).unwrap(), b"replacement");
    assert_eq!(db.grid(id).unwrap().listed, grid.listed);
}

#[test]
fn registration_rolls_back_on_a_database_error() {
    let base = tempfile::tempdir().unwrap();
    let zip = archive(
        base.path(),
        KIT,
        &[("Kit/One.wav", b"first"), ("Kit/Two.wav", b"second")],
    );
    let (dir, pack) = unpack(&zip, base.path()).unwrap();
    let db = Connection::open_in_memory().unwrap();
    ensure(&db).unwrap();
    db.execute_batch("CREATE TRIGGER reject_list BEFORE INSERT ON sampler_list_tracks BEGIN SELECT RAISE(ABORT, 'test'); END;").unwrap();
    assert!(register_pack(&db, &dir, &pack).is_err());
    assert!(lists(&db).unwrap().is_empty());
    assert!(all_samples(&db).unwrap().is_empty());
}

#[test]
fn a_bad_archive_checksum_never_publishes_a_partial_wav() {
    let base = tempfile::tempdir().unwrap();
    let file = archive(base.path(), KIT, &[("Kit/One.wav", b"one sample")]);
    let mut bytes = std::fs::read(&file).unwrap();
    let i = bytes.windows(10).position(|w| w == b"one sample").unwrap();
    bytes[i] ^= 0xff;
    std::fs::write(&file, bytes).unwrap();
    let dir = base.path().join("PRESET");
    assert!(super::archive::factory(&file, &dir).is_err());
    assert!(!dir.join("Kit/One.wav").exists());
}

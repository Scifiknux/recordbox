//! Sample packs contain a manifest, sample audio and optional analysis files.
//! Only take audio named in the manifest. Never overwrite an existing sample
//! or follow a link inside a kit, even when some of the kit is missing.
use super::Pack;
use crate::export::{anlz, beat_grid};
use anyhow::{ensure, Context, Result};
use std::fs::{self, File};
use std::io::{self, BufReader, Read};
use std::path::{Path, PathBuf};
use zip::ZipArchive;

type Archive = ZipArchive<BufReader<File>>;

fn safe_location(name: &str) -> bool {
    !name.contains(['\0', '\\', ':'])
        && name.split('/').all(|p| !matches!(p, "" | "." | ".."))
        && !name.starts_with("Anlz/")
        && !name.starts_with("__MACOSX/")
        && crate::audio::has_audio_extension(Path::new(name))
}

fn directory(dir: &Path) -> Result<()> {
    match fs::create_dir(dir) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
            ensure!(
                dir.symlink_metadata()?.is_dir(),
                "Expected a directory at {}",
                dir.display()
            );
            Ok(())
        }
        Err(e) => Err(e.into()),
    }
}

/// Check each component when opening for registration as well as extraction.
/// The caller may be reusing an existing folder.
fn target(dir: &Path, name: &str, create: bool) -> Result<PathBuf> {
    ensure!(safe_location(name), "Invalid sample location");
    ensure!(dir.symlink_metadata()?.is_dir(), "Invalid sample folder");
    let mut path = dir.to_owned();
    let mut parts = name.split('/').peekable();
    while let Some(part) = parts.next() {
        path.push(part);
        if parts.peek().is_some() {
            if create {
                directory(&path)?;
            } else {
                ensure!(
                    path.symlink_metadata()?.is_dir(),
                    "Invalid sample subfolder"
                );
            }
        }
    }
    Ok(path)
}

pub(super) fn sample_path(dir: &Path, name: &str) -> Option<PathBuf> {
    let path = target(dir, name, false).ok()?;
    path.symlink_metadata().ok()?.is_file().then_some(path)
}

fn reserve(parent: &Path, stem: &str) -> Result<PathBuf> {
    ensure!(!matches!(stem, "" | "." | ".."), "Invalid pack name");
    fs::create_dir_all(parent)?;
    ensure!(parent.symlink_metadata()?.is_dir(), "Invalid pack folder");
    // An import running concurrently may also be looking for this name.
    for i in 0u64.. {
        let path = if i == 0 {
            parent.join(stem)
        } else {
            parent.join(format!("{stem}({i})"))
        };
        match fs::create_dir(&path) {
            Ok(()) => return Ok(path),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e.into()),
        }
    }
    unreachable!()
}

fn metadata(zip: &mut Archive, name: &str) -> Result<Vec<u8>> {
    let entry = zip.by_name(name)?;
    let len = entry.size();
    ensure!(
        entry.is_file() && !entry.is_symlink() && len <= 16 * 1024 * 1024,
        "Invalid {name}"
    );
    let mut bytes = Vec::new();
    entry.take(len + 1).read_to_end(&mut bytes)?;
    ensure!(bytes.len() as u64 == len, "Incomplete {name}");
    Ok(bytes)
}

fn grid(zip: &mut Archive, id: i64) -> Option<String> {
    // importSamplerPackBeatInfo uses the TRACK id, not its index in the list.
    let dat = metadata(zip, &format!("Anlz/{id:05}.DAT")).ok()?;
    anlz::validate(&dat).ok()?;
    let grid = beat_grid::from_sections(&anlz::section_list(&dat), &[])?;
    crate::db::grid::encode(&grid).ok()
}

/// True if this path now contains the pack's actual audio. An existing
/// user edit takes priority and must not inherit the factory beat grid.
fn install(zip: &mut Archive, index: usize, path: &Path, reuse: bool) -> Result<bool> {
    let entry = zip.by_index(index)?;
    ensure!(
        entry.is_file() && !entry.is_symlink(),
        "Expected a sample file"
    );
    let size = entry.size();
    let mut source = entry.take(size.checked_add(1).context("Invalid sample length")?);
    match path.symlink_metadata() {
        Ok(meta) => {
            ensure!(
                reuse && meta.is_file(),
                "Refusing to replace {}",
                path.display()
            );
            if meta.len() != size {
                return Ok(false);
            }
            use sha2::{Digest, Sha256};
            let mut expected = Sha256::new();
            let mut existing = Sha256::new();
            ensure!(
                io::copy(&mut source, &mut expected)? == size,
                "Incomplete sample"
            );
            io::copy(&mut File::open(path)?, &mut existing)?;
            return Ok(expected.finalize() == existing.finalize());
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e.into()),
    }
    // Read to EOF to verify the archive CRC before publishing the file.
    let mut tmp = tempfile::NamedTempFile::new_in(path.parent().context("No sample folder")?)?;
    ensure!(
        io::copy(&mut source, tmp.as_file_mut())? == size,
        "Incomplete sample"
    );
    tmp.persist_noclobber(path).map_err(|e| e.error)?;
    Ok(true)
}

pub(super) fn unpack(path: &Path, destination: &Path, factory: bool) -> Result<(PathBuf, Pack)> {
    let mut zip = Archive::new(BufReader::new(File::open(path)?))?;
    let xml =
        metadata(&mut zip, "sampler_pack.xml").context("Missing or damaged sampler_pack.xml")?;
    let mut pack = super::parse_pack_xml(&String::from_utf8_lossy(&xml));
    for track in &mut pack.tracks {
        track.location = track.location.replace('\\', "/");
        ensure!(
            safe_location(&track.location),
            "Invalid sample location in sampler_pack.xml"
        );
    }
    if factory {
        pack.tracks
            .retain(|t| t.location.to_ascii_lowercase().ends_with(".wav"));
    }
    ensure!(!pack.tracks.is_empty(), "The pack holds no samples.");
    let dir = if factory {
        if let Some(parent) = destination.parent() {
            fs::create_dir_all(parent)?;
        }
        directory(destination)?;
        destination.to_owned()
    } else {
        let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("pack");
        reserve(destination, stem)?
    };
    let mut installed = std::collections::HashMap::new();
    for t in &pack.tracks {
        let name = &t.location;
        // A TRACK may appear in more than one list or share its file.
        let matches = if let Some(&same) = installed.get(name) {
            same
        } else {
            let Some(index) = zip
                .index_for_name(name)
                .or_else(|| zip.index_for_name(&name.replace('/', "\\")))
            else {
                // Packs can include references to missing samples.
                continue;
            };
            let file = target(&dir, name, true)?;
            let same = install(&mut zip, index, &file, factory)
                .with_context(|| format!("Importing {name}"))?;
            installed.insert(name.clone(), same);
            same
        };
        if matches {
            if let Some(json) = grid(&mut zip, t.id) {
                pack.grids.insert(t.id, json);
            }
        }
    }
    pack.tracks.retain(|t| installed.contains_key(&t.location));
    ensure!(
        !pack.tracks.is_empty(),
        "No listed sample audio in the pack."
    );
    Ok((dir, pack))
}

pub(crate) fn factory(pack: &Path, dir: &Path) -> Result<Pack, String> {
    unpack(pack, dir, true)
        .map(|(_, p)| p)
        .map_err(|e| format!("{e:#}"))
}

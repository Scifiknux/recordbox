//! Groove Circuit presets are ordered sampler lists. Import local packs
//! through the same reader and database as the sampler browser.
use super::{PresetTrack, FACTORY_KIT, SLOTS};
use crate::sampler_lib::{self, Pack};
use rusqlite::Connection;
use std::path::{Path, PathBuf};

pub(super) type Installed = Result<(PathBuf, Pack), String>;
pub(super) type Slots = [Option<PresetTrack>; SLOTS];

pub(super) fn factory(source: &Path, dir: PathBuf) -> Installed {
    let pack = sampler_lib::archive::factory(source, &dir)?;
    Ok((dir, pack))
}

fn slot(path: &Path, bpm: f32, grid: Option<crate::model::BeatGrid>) -> PresetTrack {
    PresetTrack {
        id: 0,
        name: path
            .file_stem()
            .unwrap_or_default()
            .to_string_lossy()
            .into_owned(),
        url: path.to_string_lossy().into_owned(),
        bpm: if bpm > 0. {
            bpm
        } else {
            grid.as_ref().map_or(0., |g| g.first_bpm() as f32)
        },
        first_beat: grid
            .and_then(|g| g.anchors.first().map(|a| a.time as f32))
            .unwrap_or(0.),
    }
}

/// A missing track leaves a blank slot instead of shifting the later pads.
pub(super) fn first_kit(dir: &Path, pack: &Pack) -> Slots {
    let list = pack
        .lists
        .iter()
        .find(|l| l.name == FACTORY_KIT && !l.keys.is_empty())
        .or_else(|| pack.lists.iter().find(|l| !l.keys.is_empty()));
    std::array::from_fn(|i| {
        let t = match list {
            Some(l) => {
                let key = *l.keys.get(i)?;
                pack.tracks.iter().find(|t| t.id == key)?
            }
            None => pack.tracks.get(i)?,
        };
        let path = dir.join(&t.location);
        let grid = pack
            .grids
            .get(&t.id)
            .and_then(|s| crate::db::grid::decode(s));
        Some(slot(&path, t.bpm.unwrap_or(0.) as f32, grid))
    })
}

/// The four optional menu entries refer to lists in an imported samples
/// pack. Merely having a playlist by the same name does not qualify.
pub(crate) fn downloaded_id(conn: &Connection, kit: &str) -> Option<i64> {
    conn.prepare_cached(
        "SELECT l.id FROM sampler_lists l
         JOIN sampler_lists f ON f.id=l.parent_id
         JOIN sampler_pack_roots p ON p.list_id=f.id
         WHERE f.name='GROOVE CIRCUIT FACTORY SAMPLES PACK'
           AND l.name=?1 AND l.attribute=2
           AND EXISTS(SELECT 1 FROM sampler_list_tracks WHERE sampler_id=l.id)
         ORDER BY l.id DESC LIMIT 1",
    )
    .ok()?
    .query_row([kit], |r| r.get(0))
    .ok()
}

pub(crate) fn list_slots(conn: &Connection, list: i64) -> rusqlite::Result<Slots> {
    let samples = sampler_lib::list_samples(conn, list)?;
    let mut slots: Slots = Default::default();
    for (target, s) in slots.iter_mut().zip(samples) {
        let path = Path::new(&s.path);
        if path.is_file() {
            let grid = sampler_lib::pack_grid::for_path(conn, &s.path)?;
            *target = Some(slot(path, s.bpm100 as f32 / 100.0, grid));
        }
    }
    Ok(slots)
}

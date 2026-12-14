//! Keep a kit's supplied grid with the sample until a collection import.
//! Waveform and key analysis can then run without re-detecting this grid.
use crate::db::Db;
use crate::model::{BeatGrid, Track};
use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;

fn stamp(path: &Path) -> Option<(i64, i64)> {
    let m = path.symlink_metadata().ok()?;
    if !m.is_file() {
        return None;
    }
    let time = m
        .modified()
        .ok()?
        .duration_since(std::time::UNIX_EPOCH)
        .ok()?;
    Some((
        i64::try_from(m.len()).ok()?,
        i64::try_from(time.as_nanos()).ok()?,
    ))
}

pub(super) fn record(
    conn: &Connection,
    id: i64,
    path: &Path,
    grid: Option<&String>,
) -> rusqlite::Result<()> {
    if let Some((json, (bytes, ns))) = grid.zip(stamp(path)) {
        conn.execute(
            "INSERT OR REPLACE INTO sampler_pack_grids(sample_id,bytes,modified_ns,json) VALUES(?1,?2,?3,?4)",
            params![id, bytes, ns, json],
        )?;
    } else {
        conn.execute("DELETE FROM sampler_pack_grids WHERE sample_id=?1", [id])?;
    }
    Ok(())
}

pub(super) fn existing_root(conn: &Connection, dir: &Path) -> rusqlite::Result<Option<i64>> {
    conn.query_row(
        "SELECT p.list_id FROM sampler_pack_roots p JOIN sampler_lists l ON l.id=p.list_id WHERE p.dir=?1",
        [dir.to_string_lossy()], |r| r.get(0)
    ).optional()
}

pub(crate) fn for_path(conn: &Connection, path: &str) -> rusqlite::Result<Option<BeatGrid>> {
    let mut get = conn.prepare_cached(
        "SELECT g.bytes,g.modified_ns,g.json FROM sampler_samples s
         JOIN sampler_pack_grids g ON g.sample_id=s.id WHERE s.path=?1",
    )?;
    let Some((bytes, ns, json)) = get
        .query_row([path], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, i64>(1)?,
                r.get::<_, String>(2)?,
            ))
        })
        .optional()?
    else {
        return Ok(None);
    };
    if stamp(Path::new(path)) != Some((bytes, ns)) {
        return Ok(None);
    }
    Ok(crate::db::grid::decode(&json))
}

/// A sample may have been modified or its grid edited since import.
pub(crate) fn for_analysis(db: &Db, id: i64, path: &str) -> Option<BeatGrid> {
    let supplied = for_path(&db.conn, path).ok()??;
    let current = db.grid(id)?;
    crate::app::grids_match(&supplied, &current).then_some(current)
}

/// Only for new collection entries. A re-import must never replace the
/// owner's grid. Commit both rows before auto-analysis can start.
pub(crate) fn insert_imported(db: &Db, mut t: Track) -> anyhow::Result<i64> {
    let Some(grid) = for_path(&db.conn, &t.path)? else {
        return db.insert_track(&t);
    };
    let tx = db.conn.unchecked_transaction()?;
    t.bpm = grid.first_bpm();
    let id = db.insert_track(&t)?;
    db.save_grid(id, &grid)?;
    tx.commit()?;
    Ok(id)
}

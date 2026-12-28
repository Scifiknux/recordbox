> Current legacy export status (2026-12-19): new mobile candidates include both OneLibrary

> In file paths, `*` matches the existing name prefix. Verify the full path before using a match.
> and legacy PDB with shared assets. See [LEGACY_EXPORT_VALIDATION.md](LEGACY_EXPORT_VALIDATION.md)
> for current publication/recovery behaviour, independent parser checks and uncompleted
> physical hardware gates. The dated OneLibrary-only observations below are historical.

# Experimental XDJ-AZ writer validation — 2026-12-16

Hardware compatibility is awaiting the user's XDJ-AZ test. This is an experimental OneLibrary export, not verified production writeback. No legacy export.pdb is generated. Existing nonempty USB libraries remain protected by the app; the user explicitly authorized replacing disposable drive 5859028099 for this test.

## Prepared disposable USB

The original drive's 378 visible files (607,897,790 bytes, including all 90 audio files) were copied and SHA256-verified before replacement. Original backup:

`~/Library/Application Support/* Development/USB Backups/5859028099-before-writer-20261216`

The backup includes `backup-manifest.json`. Volume UUID: `D55EF14C-1FE0-3631-984E-136751BFDE0C`.

The fresh candidate contains 49 original catalog tracks plus one generated test track. The 41 original audio files outside the catalog remain in the backup. Expect 50 tracks and three playlists:

- Sound Check: 23 entries
- Meme: 26 entries
- the writer test: two entries, generated test first and edited original second

Candidate, expected metadata and validation reports are archived privately at:

`~/Library/Application Support/* Development/Export Candidates/5859028099-20261216`

## Hardware checks

Record AZ firmware, any error codes and which track/action failed. Start with low output volume.

1. Insert the drive. Confirm library and all three playlists appear, with the counts and order above.
2. Open the **120 BPM** writer test track. Confirm 16-second playback, 120 BPM, visible waveform and grid starting at zero. Check memory cue at 1 second, hot A at 2 seconds, and hot B loop from 4 to 8 seconds. Check seeking and loop playback by ear.
3. Open **Hits 2021 (feat. Trinix) [Mashup]**, the second entry in the test playlist. Confirm 122.45 BPM, first beat at 0.25 seconds, added memory cue at 1.234 seconds and hot A at 2 seconds. Other existing cues should remain.
4. Check several unchanged tracks: artwork, overview/detail waveforms, beatgrid, memory/hot cues and loops. Try long MP3/M4A and available lossless audio. Verify load/seek time and audible cue precision; zero decoder seek hints in edited cues require particular scrutiny.
5. Eject/reinsert and repeat a load. If the AZ changes analysis/cues, reconnect to the app and verify hardware precedence plus cue conflict prompts. Do not assume generated waveforms or bars are correct merely because the catalog loads.

## Software verification completed

- Signed iPhone and simulator builds passed; updated signed app installed on CJiPhone.
- Native writer regression tests passed: metadata, Unicode/apostrophes, duplicate/empty ordered playlists, cue/loop roundtrip, explicit first beat, invalid codec rejection, nonempty target refusal, interrupted copy/publication resume, owned rollback and foreign-file protection.
- Independent SQLCipher reader authenticated the actual USB catalog and passed SQLite integrity checks: 50 tracks, three playlists, 51 memberships; category/sort/menu defaults checked.
- Independent analysis parser checked section sizes, paths, beat timestamps and PQT2 checksums/fractions, cues/loops and waveform structure. Counts: 49 memory cues, 56 hot cues, eight loops, 32 artwork references and 48 retained phrase sections.
- All 329 actual USB manifest hashes matched. Unchanged source sections in 144 analysis files matched byte-for-byte except rewritten audio paths. Generated audio verified as supported 16-bit 44.1 kHz PCM.
- These are software checks, not hardware approval. Physical Files-provider publication/interruption testing remains outstanding.

## App workflow and recovery

USB Sync Manager → Library → USB → select playlists/All → enable Metadata/BPM, Beatgrid and Waveforms → Build experimental XDJ-AZ export → Write/resume on an empty test USB. Cues, hot cues, key and known plays follow selected supported options. Audio stays in the library too. Export uses native Swift/system frameworks, without a desktop or network dependency.

Builds stage locally with manifest hashes and readback validation. Publishing journals its transaction, copies audio first and publishes PIONEER last. If interrupted, keep the same local stage and select the same USB to resume. Rollback interrupted test export only removes the matching owned transaction after validating completed trees; unexpected files are rejected. Completed exports cannot be removed by that rollback action. Files-provider moves are not established to be atomic or power-loss-safe. Keep the original backup separately.

To restore the original disposable drive on this Mac, first eject it from the AZ, reconnect, verify the volume UUID above and preserve any hardware results. Remove only this disposable volume's generated Contents/PIONEER and exporter manifest, then copy the backup Contents/PIONEER trees back (not backup-manifest.json). Verify each restored file against backup-manifest.json before ejecting. Do not restore into a production drive or mix original catalogs with new audio paths. Restoration has not been performed; the test export remains available for hardware review.

## Remaining limits

No legacy PDB writer or dual-format synchronization; no overwrite/merge of existing hardware catalogs. Generated waveforms are approximate, generated phrase/vocal analysis is unavailable, and changing a grid drops stale phrase tags. Unchanged source analysis is preserved where matched. New/edited cues use default colors and zero decoder seek hints. My Tags/history and cue-color editing are not exported. Supported codec checks can reject imports that the app can preview; incompatible linear PCM can now produce a 24-bit WAV export copy, while other unsupported formats remain blocked. Stages consume additional local storage; automatic cleanup and interrupted local-analysis resume are not implemented. No hardware performance or gig-readiness claim is made.

## Follow-up: reported corruption / older-analysis warning

Inspection after the user added a Rekordbox export found 1,622 OneLibrary tracks/35 playlists versus 1,620 legacy tracks/34 playlists. Both native catalog parsers pass; independent SQLCipher authentication, SQLite integrity and foreign-key checks pass. All catalog-referenced audio and DAT files exist. The two OneLibrary-only tracks are the edited Hits 2021 and generated 120 BPM writer test. Their contentLink fields remain zero; original and newly exported reference tracks use nonzero analysis bitmasks. This establishes format divergence and writer mismatches, not a demonstrated SQLite corruption cause. The exact device/application and corruption error text still need confirmation.

The quoted Rekordbox older-analysis warning alone does not establish database corruption. Writer revision 2 corrects observed audio-path hashing for ANLZ folders, baseline contentLink 0xC0700 (788224), and one-based playlist membership positions. Two published path vectors and all 49 original reference paths independently match the hash calculation. A third public path example was inconsistent with its own stated algorithm and was excluded. No claim is made that these fixes alone eliminate the warning or establish hardware compatibility. Old revision-1 stages cannot publish again; they are retained for diagnosis and owned interruption rollback.

A separate app-side defect rejected an entire USB when all loaded ANLZ files exceeded 128 MB and reported the generic damaged/unsupported database error. This drive has approximately 364 MB of analysis. Runtime import, reconciliation and export-source discovery now retain a lightweight index and load/revalidate one track's analysis at a time. The 64 MB individual-file and 128 MB per-track bounds remain, with revision checks between indexing and loading. A scan may still take time and reads each analysis file to calculate its revision. Catalog connection and analysis-refresh errors are now distinguished.

The current PIONEER tree and manifest differences were preserved under the private USB Diagnostics directory before troubleshooting. No repair/re-export, deletion or other write was made to the USB during this follow-up. Its original pre-writer full backup remains available. A fresh disposable export built with revision 2 still needs Rekordbox and XDJ-AZ validation; existing mixed libraries are not automatically rewritten.

## Hardware result: track-load reboot

The revision-2 app export failed XDJ-AZ playback validation: track loading briefly displayed analysis then rebooted the player before Play. Revision 3 addresses observed seek/grid/cue header differences, but a causal fix is not yet established. [Controlled comparison and recovery](XDJ_AZ_CRASH_20261217.md) supersede earlier untested compatibility assumptions. Production export is not enabled.

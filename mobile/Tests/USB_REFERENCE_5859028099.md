# Rekordbox USB reference: 5859028099

> In file paths, `*` matches the existing name prefix. Verify the full path before using a match.

## Read-only inspection — December 16, 2026

The user supplied this drive in response to the request for a Rekordbox export reference. It was inspected without writing to the USB. All 288 copied PIONEER file hashes were rechecked afterward and remained identical. No audio was copied, transcoded, removed or modified. The drive is FAT32, approximately 250 GB. This inspection does not independently establish the AZ firmware used or verify hardware playback.

Private development reference data is stored outside the repository at `~/Library/Application Support/* Development/USB References/5859028099-20261216` (restricted directory permissions). It includes encrypted and verified decrypted catalog copies, ANLZ/artwork/settings, manifests and reports. **Do not commit or upload these user-library files.** Temporary inspection copies also remain under `/tmp/*-reference-5859028099`.

## Inventory and agreement

- Both legacy `export.pdb` (241,664 bytes) and OneLibrary `exportLibrary.db` (139,264 bytes), plus `exportExt.pdb` (73,728 bytes).
- OneLibrary WAL: 8,272 bytes, two committed frames for page 24. Native authenticated WAL replay and an independent SQLCipher engine agree on the resulting content records. SQLite integrity check returned `ok`; SQLCipher integrity checking reported no errors. SQLite was opened only on Mac-side copies.
- Both native catalog readers recovered 49 tracks, two playlists and 49 memberships (23 and 26). After normalizing leading slashes, track paths, ordered playlist memberships, title/artist/album/genre/BPM/key/rating/duration all match between formats.
- All 49 referenced audio paths, ANLZ paths and 32 external artwork references exist on the source volume. There are 128 JPEG artwork files. Raw string path comparison needs Unicode/case normalization; physical file identities were used when counting unreferenced audio.
- The volume contains 90 audio files (74 MP3, 10 WAV, 4 M4A, 2 AIF). Forty-one audio files are outside the current catalog references. Their purpose is unknown; they were retained and should not be automatically deleted or treated as broken catalog entries.
- Two playlist-sync XML files agree and include source DB identity, AllPlaylists/IncludeCue flags and per-playlist source/device IDs. These are sync bookkeeping, not substitutes for the catalogs.

## Analysis reference

All 49 DAT/EXT/2EX sets passed native cue/grid/three-band waveform reading. Independent section walking also found valid declared sizes and section boundaries.

- 47 memory cues and 54 hot-cue entries, covering slots A–H.
- Seven hot-cue loop entries and 37 extended cue entries with nonempty comments.
- PQTZ grids and PQT2 extended grids in all 49 sets. Thirty-seven PQT2 headers use `0x01000002`; twelve use **`0x02000002`**. All 49 extended lists have matching counts, first/last entries and beat-entry checksums against their DAT grids. Both trailing header words are zero in this reference.
- PWAV/PWV2 previews, PWV3/PWV4/PWV5 color/legacy waveforms, PWV6/PWV7 three-band waveforms, and PWVC sections.
- PSSI phrase sections and PVDI vocal-analysis sections in every analysis set. Their presence/structure was inventoried; this is not a claim that the mobile app decodes or exports those analyses.

The native grid reader currently supports fractional timing for `0x01000002` and the earlier AZ reference’s `0x03000002`. It safely falls back to DAT millisecond timing for the twelve `0x02000002` sets. Supporting and regression-testing this additional real variant is a concrete remaining reader task. The meaning of the variant word was not established by this inspection.

## Catalog schema and export implications

OneLibrary has 22 tables, including content, artist/album/genre/key/color/label, playlist/membership, image, cue, player menu/category/sort settings, property, My Tags, history and hot-cue-bank tables. Important content fields beyond the initial reader include image IDs, file properties, source/master identities, analysis flags and update counters. The image table supplies paths; it is not a content `imageFilePath` column.

The catalog cue table is empty even though ANLZ contains populated cues/loops. Exporting cue-table rows alone would therefore fail to reproduce this reference. Play counts vary from zero to sixteen. The property table contains a library identity, content count and date. Twenty-eight My Tag definitions are present but there are no track/My Tag membership rows. Player menus/category/sort defaults are populated and need preservation or validated generation by a writer.

This fixture substantially improves catalog/schema, populated cue/loop/comment and analysis validation coverage. Still absent from this reference are nested playlist folders, duplicate playlist membership, populated hot-cue banks/history and nonzero PQT2 bar-origin trailer examples. Keep synthetic edge-case fixtures too. The existing app is not a complete serializer: transactional dual-catalog/ANLZ output, artwork/phrase/vocal preservation, recovery and actual XDJ-AZ loading must still be implemented and validated before hardware export is enabled.

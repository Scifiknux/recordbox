# Physical-device validation

> In file paths, `*` matches the existing name prefix. Verify the full path before using a match.

## Deployment status — December 14, 2026

CJiPhone is paired and available as an iPhone 17 Pro running iOS 27.2.1. The project targets iOS/iPadOS 17 or later. Development team KUXBMU9W4Y identifies CJ Pollock in the installed Apple Development certificate and has been selected for the app.

After Apple Account setup, the signed build succeeded and Xcode installed and launched the app on CJiPhone on December 14, 2026 (process 4539). Signing used CJ Pollock team KUXBMU9W4Y and the development provisioning profile. The earlier missing-account/profile blocker is resolved. Physical USB folder access and audible playback remain unvalidated.

## Disposable-media test procedure

Record the device/OS, app revision, drive model, filesystem, adapter/power setup, library origin, audio codecs, and results for each step. Use only a spare drive containing a copy of the library. Preserve an untouched full copy, including audio and PIONEER, elsewhere before testing. A prep snapshot contains metadata only and cannot restore a full USB library.

1. Confirm the disposable drive appears in Files. Launch the app without a desktop or server and select Open USB Drive → the drive root.
2. Compare track counts, metadata, nested playlist names, order, and duplicate membership with the source library. Confirm dual-format detection; OneLibrary-only drives must report unsupported.
3. Play known MP3, AAC/M4A, WAV, and AIFF samples where available. Record audible playback, pause/resume, scrubbing, waveform loading, and any codec failures. Confirm file paths containing spaces and Unicode work.
4. Edit metadata, playlist order, and cues. Relaunch and reselect the same root to check draft persistence. Confirm the UI identifies edits as preparation drafts.
5. Save a prep snapshot and import a small audio file. Confirm new files appear only in the folder ending in ` Prep` and original audio and all PIONEER files remain byte-identical to the untouched copy.
6. Disconnect using the app action while playing; confirm playback stops. Reconnect and reopen. On the disposable copy only, also test an unexpected unplug during playback and reopening afterward. Record errors, hangs, and draft recovery.
7. Cancel the Files picker, choose a folder without PIONEER, and test read-only media if available. Errors should leave the existing library usable.
8. Repeat relevant steps on a physical iPad. Simulator results do not establish physical USB behavior.

## Writeback release gates

PDB, ANLZ, and OneLibrary writeback are unimplemented and disabled. Future serializers must first produce files in isolated disposable output directories. Preserve unknown fields and verify referential integrity, ordering, duplicate membership, and dual-format consistency with independent readers. Exercise process interruption at every transaction stage and demonstrate rollback from a full backup. Reject source revisions changed since opening. Only enable production writeback after independent-reader and real CDJ/XDJ verification; record reader versions and hardware/firmware results. Never describe draft edits as hardware compatible before that verification.

## December 15 player and import update

Signed iPhone and simulator builds passed. The updated app installed and launched on CJiPhone through devicectl after reconnecting the device. Simulator checks observed embedded artwork in the list and player, layered low/mid/high waveform colors, four tabs, horizontal waveform seeking, an exact two-second four-beat jump at 120 BPM, and hold-to-open playlist selection. Playlist-specific removal, directional swipe discrimination, and reorder destinations have model regression coverage. The final removal swipe and hold-drag gesture still need hands-on physical validation; simulator mouse-drag automation did not reliably synthesize those touch sequences. Reordering currently covers visible rows without edge auto-scroll.

Generated WAV, AAC/M4A, and Apple Lossless M4A fixtures decoded and produced waveforms; corrupt audio was rejected. This does not reproduce the user's specific NAS M4A batch failure. The actual phone diagnostic reported zero raw directory entries on HomeBase with security-scoped access granted. The new POSIX fallback and batch-scope retention need a physical NAS retry; do not claim NAS folder import is fixed. Source audio and PIONEER files remain untouched.


## December 15 selection and playback update

Signed generic-device and iPhone simulator builds passed. Simulator UI checks verified long-press selection, multiple checked rows, floating actions, and creation of a playlist with exactly the selected tracks. Regression tests cover batch playlist/library removal, monotonic playback-clock behavior, and decoded seek offsets for WAV/AAC/ALAC. Native swipe reveal, hold-drag reorder, actual 60–120 Hz frame delivery, and audible seek latency require hands-on device checks. No production database writeback is enabled.

On CJiPhone, check: swipe a row left to expose red trash; cancel removal; hold a row and tap a second; use + to add both to an existing/new playlist; confirm playlist-only removal retains library tracks. Test the waveform-only bottom strip, tap to pause/play, scrub, repeated ±4-beat jumps, artwork background and highlighted current row. Measure frame delivery and audible latency rather than treating the requested display-link rate as a measured result.

The final December 15 update was installed and launched successfully on CJiPhone using CJ Pollock Personal Team KUXBMU9W4Y. Simulator playback checks confirmed colored waveform rendering, paused four-beat seek feedback, tap-to-play on the waveform-only library strip, and current-track highlighting. Temporary simulator fixtures were removed after validation. This does not establish measured device frame rate or audible latency.


## List playback, tap grid and live cues — December 15

Simulator checks with a disposable 120-second synthetic audio fixture verified:

- Row tap starts audio directly; the active thumbnail pauses/resumes at the retained position.
- Bottom-waveform tap opens the full editor without stopping or resetting playback.
- Edit beatgrid shows a compact waveform with downbeat/tap/ML controls. A live downbeat at 18.429 seconds snapped to 18.499 seconds on a 120 BPM synthetic click pattern.
- Cues uses the same native waveform. Hot cue B recorded during playback at 37.024 seconds; a paused memory cue recorded at 44.796 seconds. Saving persisted both cues and the aligned grid, confirmed by reading the simulator draft JSON.

Model regressions cover jittered beat taps, interrupted/invalid taps, phase/tempo correction with weaker offbeat distractors, silence/constant-energy rejection, actual WAV decoding and grid JSON round trips. Cue regressions cover exact timestamps, occupied-slot replacement preserving other cues/loops, and invalid-time rejection. These tests do not establish real-music accuracy, musical downbeat identification, audible device latency, or CDJ-compatible export. The model learns transient strengths per audio window; bar identity remains user supplied. Physical playback, pad ergonomics and real-music snapping require hands-on review.

The final list-playback/grid/cue update passed signed generic iOS and simulator builds and was installed and launched on CJiPhone with CJ Pollock Personal Team KUXBMU9W4Y. Core, playback/import and audio-analysis regression suites passed. The temporary simulator audio/draft fixture was removed after checking persisted output. Physical real-music grid accuracy and device cue timing remain to be validated.


## Persistent cache and additive grid update — December 15

Device and simulator builds passed. Regression checks passed for persistent waveform binary round trips, SHA-256 corruption rejection, metadata-key invalidation, fresh-cache-instance reload, momentum decay/bounds, legacy grid decoding, additive anchor retention, mapping inversion, duplicate/early touch rejection and rolling-median correction samples. Audio-analysis regressions remain passing.

A read-only copy of the named Said The Sky/We The Kings track generated 20,160 envelopes. On the development Mac, initial generation/cache write took about 0.25 seconds and a fresh disk-cache instance loaded in about 0.004 seconds; these are not iPhone timings or accuracy measurements. The preliminary BPM estimate disagreed with the user's saved manual tempo; manual grids are therefore preserved. The original phone audio and grid were not changed by this investigation.

Simulator UI verified a preloaded waveform on selection, high-contrast grid lines above it, removed duration selector, the single square tap pad and info sheet. A paused correction at 100.7957 seconds persisted a third anchor while retaining the first anchors at 0.35 and 51.6014 seconds. Temporary simulator audio/draft/cache fixtures were removed.

Hands-on CJiPhone checks still needed: two-finger pinch throughout playback, flick/release momentum forward/backward and while paused, interruption by new touch/seek/pause, waveform response after relaunch, cache eviction/missing media, large-library background load, and real-music grid correctness. Momentum is seek-based and does not implement continuous reverse/pitched vinyl sound. Saved analysis drafts are not automatically re-fingerprinted when an external app modifies audio at the same path; waveform cache keys do detect metadata/head/tail changes.

The user's hardware is **XDJ-AZ**. Its AlphaTheta manual specifies OneLibrary/Device Library Plus; a legacy PDB-only export cannot satisfy this hardware test gate. Neither production PDB nor OneLibrary writing is enabled. Use a disposable complete USB copy, independent database/ANLZ readers and full rollback/interruption tests before claiming hardware compatibility. See the updated README export-validation gate.

Installed and launched the final update on CJiPhone with CJ Pollock Personal Team. A post-launch copy of its local library confirmed all four tracks and all pre-existing manual grids were retained. Independently parsing the generated phone cache files in Python verified RBW4 headers, envelope counts, finite bounded channel values and SHA-256 integrity. Pinch/flick ergonomics and audible behavior still require user touch testing.


## List reliability, global grid fitting and bidirectional copies — December 15

Signed iOS and iPhone simulator builds passed. Native sibling buttons replace nested row tap gestures; cancellation-aware GestureState releases held rows, and selection icons have their own button targets. Simulator checks with disposable copies of the user's Finesse Remix and Le Freak verified pause/resume, selecting Le Freak while Finesse plays, hold-to-select and selecting the second checkmark. Physical touch/reorder cancellation still needs user verification.

Grid regressions cover noisy tap groups separated by 30/60 seconds, robust whole-track tempo/phase fitting with an outlier, explicit first-beat phase lock, mapping/inverse consistency, octave normalization, weak evidence rejection and the >4 BPM gate. A generated 72-second WAV with 120/120/126 BPM regions passed the actual three-window audio detector. Musical accuracy on the user's tracks remains unvalidated; large tempo/count aliases across gaps may still need manual correction.

Pure transfer tests verify a known SHA-256, source/production sentinel preservation, unique staging cleanup, symlink rejection, duplicate-copy deduplication and playlist membership preservation. The isolated iOS-store executable additionally passed OneLibrary-only audio access, selected-track copy to USB Prep, retry, copy back preserving destination edits, a new USB track import, playlist transfer, reconnect persistence, missing-file handling and backup creation. No real USB/PIONEER database was written. The tests use injected temporary library roots, not the user's app library.

The final build was installed on CJiPhone with CJ Pollock Personal Team and launched. USB audio-copy behavior on physical storage, filesystem/provider disconnection and full-drive conditions still need disposable-media testing. These are prep/audio copies; PDB/OneLibrary/ANLZ serialization and hardware-visible sync are still unavailable. Transfer Backups contains paired phone/USB metadata snapshots; no restore UI or automatic cleanup of hard-kill orphan copies exists yet.

## December 15 — library/USB separation and scrolling follow-up

Signed device build succeeded and was installed/launched on CJiPhone using CJ Pollock Personal Team. Main library remains local while USB catalogs are separate. Sync Manager supports playlist/field plans and explicit preparation copies; hardware sync is disabled. Native cell hold replaces the competing hold/drag chain; playlist reordering uses explicit native edit mode. Long-library simulator scrolling was observed; latest native hold behavior and physical playlist scrolling still require hands-on review.

Core/device-reader/OneLibrary and isolated simulator store regressions passed during this milestone. Independent SQLCipher 4 fixtures validate native read, re-encryption, tamper rejection and committed WAL updates. This does not establish XDJ-AZ export compatibility. SANDISK USB investigation was read-only; no catalog database exists there. See USB_FORMAT_ALIGNMENT.md.

## December 16 — hardware-first analysis and cue reconciliation

Regression tests passed for content-revision precedence, retained manual edits on unchanged refresh, unknown field preservation, semantic cue equality, durable pending conflicts, both keep/replace choices, and post-copy analysis discovery in an isolated simulator store. Native readers parsed all three read-only AZ analysis sets, including 0x03000002 PQT2 fractions and PWV7 detail. Corrupted PQT2 checksum falls back to DAT timing; truncated waveform rejects. SHA-256 confirms all original PIONEER files stayed unchanged.

Core, legacy DeviceSQL/ANLZ, OneLibrary encryption/WAL and audio-analysis regressions passed. Version-3 detector click tests cover 84/85.5/96/120/122/128 BPM. Preliminary real-file estimates were 84.00/85.50/122.00 versus AZ 83.99/85.50/122.00; these were tuning examples, not independent accuracy validation. Musical bar-one correctness remains unverified.

Hands-on follow-up: connect the disposable SANDISK drive to CJiPhone; use Sync Manager → Refresh from USB. Verify cached hardware waveform after disconnect, manual grid edits on an unchanged reconnect, then a genuinely new hardware revision. Review both cue conflict choices with a disposable track containing nonempty hardware cues. Existing examples have empty cue containers. Verify Meta waveform-source switch Save/Cancel, playback continuity during refresh and iPad layout. Physical USB provider behavior and full hardware writeback remain unvalidated; PIONEER writes remain disabled.

The December 16 signed device build succeeded and was installed on CJiPhone using the existing CJ Pollock Personal Team signing configuration. Installation preserves the app data container. Hands-on checks listed above remain outstanding.

## Mini-player editor access follow-up

Device and simulator builds passed. Simulator UI checks with a disposable audio fixture visibly opened Track Details from the bottom waveform, the card header and the playing row, with playback continuing. The card header shows title/artwork, grab handle and chevron. The test fixture was removed afterward. Physical tap ergonomics still need user confirmation.

## Unified drawer and compact header follow-up

Device and simulator builds passed. Simulator UI regression checks used one disposable track/playlist and verified header drag-up/down, waveform swipe-up, in-place editor expansion (no track sheet), thumbnail pause/resume, explicit embedded Save/Cancel controls, and compact centered collection/playlist counts/duration. An unsaved hot cue survived collapse/reopen and Save persisted it to library JSON (checked independently after UI interaction). The playlist menu visibly lists Add tracks and Delete playlist near the top, with sorting in a submenu. Test audio, track and playlist were removed afterward without changing other simulator entries.

Temporary edits remain with the current card on collapse; Save commits and Cancel restores saved values. Changing tracks or terminating the app can discard unsaved drafts. Actual iPhone/iPad drag ergonomics and iPad split-view layout still need hands-on review. USB/catalog/export behavior is unchanged.

## Directional sync, playlist browser and unified import follow-up

Core regressions and signed-device/simulator builds passed. Isolated simulator-store regressions passed for selected inbound fields, audio-off matching with no duplicate files, unmatched-track skip, new-track audio copying, durable inbound preferences, and memory-cue-only consent retaining a later hot-cue edit. The test catalog and hardware analysis sentinels remained unchanged. Existing transfer/retry, hardware revision and cue-review tests also passed.

UI checks with disposable simulator fixtures visibly verified Playlists → playlist → full-screen track list, top-left back to the playlist list, and one Import music action offering files/folders. Sync Manager opens without a drive, presents both directions, exposes the inbound audio/data switches, and supports outbound individual playlists/All (including deduplicated track count). The system folder picker initially rendered blank before loading slowly; a full picker-based fixture connection was not completed. Engine integration used the isolated store test instead. Test music, playlist rows and simulated USB folder were removed afterward.

Physical USB/iPad provider behavior remains unverified. Directional preferences are scoped to the existing catalog draft, and automatic hardware precedence remains separate from selective inbound execution. Outbound production catalog/ANLZ writeback stays disabled; this milestone does not establish XDJ-AZ export compatibility.

## Experimental native OneLibrary/ANLZ writer

Signed device and simulator builds passed. The updated app was installed on CJiPhone. Native writer regressions and independent SQLCipher/ANLZ validation passed, including validation directly from disposable USB 5859028099 after publication. Its original contents were fully backed up and verified before user-authorized replacement. See [exact test contents, hardware checklist and recovery](XDJ_AZ_WRITER_VALIDATION.md). Earlier statements that all PIONEER writing is disabled describe earlier milestones: fresh experimental exports are now available, while production overwrite and legacy PDB writing remain disabled. XDJ-AZ and physical iOS publication/interruption checks remain outstanding.

## USB Sync Manager access regression — December 16

The collection/playlist toolbar menu incorrectly hid USB Sync Manager when no USB was connected, making its connect/export workflow difficult to reach on iPhone. Its menu entry is now unconditional; both sidebar and toolbar entry points remain available during background work. Mutating sync actions remain disabled while work is active, with a progress footer. Done and swipe dismissal remain available and do not cancel background work or clear its results/errors.

Signed-device and simulator builds passed. Simulator UI regression verified Collection → menu → USB Sync Manager with no connected drive, and navigation into Library → USB with its playlist/field switches and experimental export section. The updated build was installed on CJiPhone; physical touch confirmation remains outstanding. This change does not write to any USB.

## Hot cue pads, top search and cue-conflict review — December 16

Existing Cues pads now seek on tap without overwriting; empty pads record at the current playhead. A high-priority hold opens a delete confirmation and accessibility exposes deletion. Edits still require Save. Search uses a pinned material capsule at the top of the collection/playlist content instead of system searchable placement, which moved it to the bottom on newer iOS.

Cue conflicts now open an item-based review sheet only when their review row is tapped. Automatic appearance/change-driven confirmation dialogs were removed to avoid presenting while the parent sheet or file picker is transitioning. Root status alerts are suppressed while Sync Manager is visible; status/error text appears inside the manager. The review lists selected library/USB cues and explicitly replaces selected local cue types, including deletions, through the existing atomic library save. Unchecked types are preserved. There is no USB mutation.

Device and simulator builds passed. Isolated transfer-store regressions passed, including added on-disk assertion after USB replacement, empty USB replacement/deletions and partial cue selection retaining unchecked later edits. Simulator UI with a disposable fixture verified top search, Review cues sheet opening, library A at 8s replaced by USB B at 3s, conflict disappearing and updated cues persisted to library.json. UI verified pad seek while paused, hold delete confirmation, deletion clearing the pad, and a subsequent tap setting the empty pad. Test library/audio were restored/removed afterward. Physical touch ergonomics and playback-time cue precision remain for device review.

## Corruption warning / large USB follow-up

Both native catalogs read successfully from the new USB snapshot: 1,622 OneLibrary tracks and 1,620 legacy tracks. Independent SQLCipher authentication/integrity and SQLite foreign-key checks pass. All referenced audio and DAT files exist. The two writer-test tracks appear only in OneLibrary. Their original exported contentLink flags are zero, unlike the reference exports.

Fixed three experimental writer conventions: path-derived ANLZ directory hashes (all 49 original source paths matched independently), baseline contentLink 788224, and playlist membership sequence beginning at one. Manifest revision 2 blocks publishing superseded stages while preserving recovery/rollback. Native writer regressions passed, including compatibility values, path vectors, old-stage rejection and existing transaction/cue/grid/codec cases. This remains unverified on Rekordbox/XDJ hardware and is not evidence that every compatibility fault is resolved.

Fixed the app's 128 MB aggregate analysis guard: a valid 364 MB analysis folder no longer fails as a generic damaged database. Runtime stores now use lightweight references with per-track loading and revision revalidation. Added HardwareScanTests, passing with a 135 MB synthetic library, changed-file rejection and the actual copied USB's 1,620 unambiguous analysis sets. The older eager helper remains bounded for small parser fixtures; runtime paths use hardwareIndex. Catalog and analysis-refresh errors are distinguished. Current USB files were left unchanged and its PIONEER tree was preserved privately for diagnosis.

Final verification for this follow-up: signed-device and simulator builds passed after all changes; transfer-store regressions passed with streaming analysis indexing, including selective cue replacement and persistence. DeviceSQL reader regressions also passed. Installation on CJiPhone was attempted but CoreDevice error 4016 reported the device unavailable; the fixed signed build is ready in /tmp/*-device-build. Physical deployment and exact corruption-error confirmation remain outstanding.

## Screenshot-confirmed inbound failure and compact selection

The user's screenshot identifies the generic damaged/unsupported error specifically during USB → Library with 1,622 tracks selected. This is consistent with the already reproduced whole-library analysis-size guard; the prior fixed build had not been deployed because CJiPhone remained unavailable. No further USB changes were made.

Replaced the inbound screen's full track enumeration with a selected/total count and All toggle. With All off, Choose tracks opens a separate searchable selector bound to the same durable profile. Per-track payload loading now awaits a utility task instead of reading the USB on the main actor. Signed device and simulator builds passed. Simulator navigation reached the inbound screen; full picker/scroll ergonomics still require device confirmation. A fresh installation attempt still failed with CoreDevice 4016; the phone did not appear in this Mac's USB inventory. This build has not been installed on CJiPhone.

Wireless deployment follow-up: after the user toggled iPhone Wi-Fi and reconnected, the latest signed build installed successfully on CJiPhone and launched through devicectl. This build includes streaming analysis indexing, corrected experimental writer conventions and compact inbound track selection. The user's actual USB → Library retry remains to be confirmed; installation preserved the app data container.

## Live USB connection termination — December 16

While the user reproduced a freeze/crash, devicectl observed the app running as PID 12794 and awaitTermination recorded terminatingSignal 9, without a core dump. The process exited before Instruments Activity Monitor could attach. No matching new app crash/termination report appeared in three subsequent systemCrashLogs inventories, so memory pressure versus watchdog termination is not established. Earlier jetsam files mention an older app process but do not explain this event. The phone library snapshot remained readable with 61 tracks, all with local audio references and transfer hashes. These diagnostics were preserved privately; no USB mutation or library reset was performed.

Inspection found automatic reconciliation decoded/cached every USB analysis set before identity matching against those 61 tracks. Reordered it to establish local identities/sizes, hash possible USB matches, then decode/cache only matched songs. Full SHA-256 still decides identity, duplicate USB hash matches remain skipped, and unavailable hardware fields preserve local values. Empty local libraries skip automatic analysis reconciliation. A regression supplies a structurally valid but invalid-to-decode waveform for an unrelated audio file and verifies connection does not decode it.

Added per-analysis and per-hash-chunk autorelease pools; pause preloading during connection/inbound operations. Inbound grid/cue/waveform parsing and waveform cache writes now execute in a utility task with a per-track autorelease pool. Connection shows analysis/matching progress. A throttled local usb-operation-status.json marker records the last phase for diagnosis after a kill; it is not an auto-resume journal.

HardwareScanTests passed on 135 MB synthetic analysis plus the actual copied USB's 1,620 unambiguous sets. Combined test maximum resident set size on this Mac was 137,314,304 bytes (approximately 131 MiB); this is not a physical iPhone memory measurement. Both device/simulator builds passed. Exact termination cause and stability of the next physical USB retry remain to be confirmed.

The final transfer-store regression suite passed with background parsing and selective hardware decoding, including the new unrelated-waveform case and existing cue/field/retry/source-protection cases. The revised signed build installed successfully on CJiPhone and launched. Installation preserved the app container. The next on-device USB connection/sync is still needed to establish whether the signal-9 termination is resolved.

## Experimental export: oversized artwork follow-up

The user's fresh-USB export failed locally with “Oversized artwork”, caused by the writer's 10 MB cover-data guard. Replaced the guard with ImageIO thumbnail decoding and 80/240-pixel JPEG output. External files use URL-backed ImageIO sources with original-image caching disabled; embedded data uses the same thumbnail encoder. Encoded reads remain bounded to 64 MB, pixel count to 40 megapixels. Artwork decode/read failures become track-specific omissions in the manifest; audio/catalog publication and file-system errors remain fatal. Cancellation is not converted to a warning. The last successful stage's warnings restore on launch and are reviewable from Library → USB → Artwork warnings. No existing USB files or source artwork were changed.

Verification passed: a valid PNG larger than 10 MB exported as 80/240 JPEGs with the source hash unchanged; malformed artwork and a sparse over-64-MB source produced two persisted warnings while both catalog/audio tracks completed. Manifest reload/hash validation passed. Existing writer, cue/grid/transaction/codec regressions passed. Signed-device and simulator builds passed. The updated build installed on CJiPhone; full user-library export/hardware validation remains outstanding.

## FLAC export false rejection and large-library analysis allocation

The screenshot's “FLAC export requires a 16/24-bit source” was reproducible with valid 16-bit and 24-bit FLAC fixtures: AVAudioFile's compressed stream description reports mBitsPerChannel=0 for both, while STREAMINFO and Core Audio format flags identify their source precision. The writer now parses the bounded STREAMINFO header (with optional bounded ID3 prefix), validates 16/24-bit source precision and header/decoded rate-channel consistency, and uses source precision for the exported bitDepth. Errors name the track. Audio is copied byte-identically without conversion. ALAC catalog precision follows its already-validated source-depth flags.

Also corrected deterministic analysis-path hash collisions: generated track-UUID audio names can collide in the 200,003-slot hash space. Instead of aborting with an instruction to rebuild the same names, the writer adds a suffix to the new audio filename until its hash path is unique. PPTH and catalog references use that final path. Existing source files and USB catalogs are not modified by building a candidate.

CodecExportTests passed: valid 16/24 FLAC files exported with matching catalog bitDepth and byte-identical/source-preserved audio; 32-bit rejection includes the title; truncated and ID3-prefixed headers are handled; a forced pair of colliding UUID audio paths exports to distinct valid hashed locations. Existing native writer/artwork/transaction regressions passed. Signed device and simulator builds passed. The updated build installed successfully on CJiPhone; full-library export and hardware playback remain for user validation.

## Cue timing export failure — December 17

Inspected the 1,546-track phone library and copied only the identified MP3 for diagnosis. The one cue past its stored integer-second duration was Hot G at 296.492 seconds in Like A Prayer - Autograf Remix. Actual AVAudioFile length is 296.440 seconds (13,073,004 valid frames at 44.1 kHz). AudioFilePacketTableInfo reports 576 priming + 1,620 remainder frames, yielding an encoded packet end of 296.489795918 seconds. The original cue is approximately 2.2 ms beyond that encoded endpoint, within one 150 Hz analysis frame. The previously strict playable-duration check rejected it.

Added bounded, cross-checked packet-table timing for MP3/AAC cue validation and a one-analysis-frame endpoint margin. No cue timestamp or source audio is changed. Negative/nonfinite/far-out timestamps and invalid loops still fail with the track title, hot slot/memory cue and timing bounds. This is a serializer acceptance correction, not proof of hardware seeking precision. No library or USB edits were made during diagnosis; the user song is retained privately, not as a repository fixture.

CueExportTests passed on the generated MP3 fixture and the actual privately copied source: Hot G at 296.492 seconds survives ANLZ roundtrip without altering the source/audio-copy hashes. Invalid/negative/nonfinite/far-out cues and reversed/out-of-range loops produce track/slot-specific failures. Existing writer/artwork/transaction regressions and device/simulator builds passed.

Saved A–H pads now have distinct bright colors and dark text; empty pads are muted gray. This is UI state styling only; there is no new persisted color field or USB color export claim. Computer-use inspection failed twice because the native pipe could not start. The temporary simulator cue fixture was removed and its previous library restored; physical appearance confirmation remains outstanding.

## Float WAV export copy and linear progress — December 17

The next named failure was genuine: Last Night (Anthony Rubinetti Remix) is Float32 stereo 44.1 kHz WAV, 10,348,514 frames / 234.660181 seconds. Inspection found finite samples with a maximum peak below full scale (approximately -0.10 dBFS). AlphaTheta documents integer 16/24-bit WAV support. The writer now makes a 24-bit WAV export copy for incompatible linear PCM WAV/AIFF, streaming bounded PCM buffers with no resampling/gain change. It checks source hashes, output precision/rate/channels/frame count, rejects nonfinite/out-of-range samples and removes failed partial conversions. Original library files remain unchanged.

Converted copies regenerate seek-dependent ANLZ data, keeping modeled cue/grid timing; obsolete original seek offsets and phrase/vocal analysis are not carried into the new audio encoding. Source artwork is still read from the original file. Conversion records (original/export hashes, path, reason) persist in the manifest and app's last-stage report. USB reconciliation/inbound sync matches a converted copy to its original only after actual audio bytes match the expected export hash; new imports retain their own physical hash. Ambiguous or changed payloads are not silently matched. Manifest/path preservation is required; external reorganization of converted audio is not yet supported.

USB operation views, including the collection status, now use determinate horizontal bars and one-line status text with minimumScaleFactor. Export/publish use item counts; automatic hardware scans use reading/matching phase fractions. Unknown preparation totals remain at zero. Completed operations clear their progress; late export callbacks are ignored after completion.

PCMConversionTests passed on generated stereo float WAV and the privately copied user track: source hash unchanged, same frames/rate/channels, 24-bit output, maximum sample error 5.9604645e-08, cue/grid roundtrip and valid manifest conversion identities. Clipping rejection, partial cleanup and existing-file protection passed. ConversionSyncTests passed: hardware grid update matched the original float library track, cue differences required consent and replaced correctly, inbound sync created no duplicate, and tampered audio did not inherit the recorded identity. Existing writer/artwork/transaction regression tests passed after updating the float-WAV case to expect a compatible export copy. Physical XDJ-AZ playback remains outstanding.

Final device/simulator builds passed after the progress callback completion guards. The phone's operation marker showed busy=false before installation. The updated signed build installed on CJiPhone, preserving its app container. Conversion/export regressions are software validation; physical layout fitting and the complete user-library export/XDJ-AZ test remain outstanding. No commit/push was performed.

## Failed-export cleanup and shared waveform panel — December 17

Read-only phone inventory measured 45.114 GB: 21.691 GB library audio, 22.484 GB across five incomplete experimental export stages, and approximately 0.928 GB hardware waveforms. No existing phone attempts were deleted during development. Export storage now measures eligible incomplete stages and offers explicit confirmed cleanup; new failed builds clean their own temporary stage. Exact build marker, UUID naming, root allowlist, symlink checks, active-stage protection and completed-manifest rejection restrict deletion. Large contents are removed before the marker to support interruption retry.

ExportStorageTests passed selected-only deletion, active/ready/unknown protection, symlink protection, interruption retry and library audio preservation. ExportStorageStoreTests passed failed-build automatic cleanup, explicit old-attempt cleanup, unchanged original audio hash and library cues. Final simulator and signed device builds passed.

Player and Cues share the detail/overview waveform and below-waveform key/BPM/position row. Player's duplicate title/thumbnail header was removed. The collapsed collection card now extends over the bottom safe-area gap. Native UI inspection remained blocked by “Sky Computer Use native pipe startup failed”; physical appearance and touch behavior still need user confirmation. No USB writes or commits were performed.

The final signed build installed and launched successfully on CJiPhone, preserving its app container. Existing failed attempts remain available for user-confirmed cleanup.

## XDJ-AZ track-load reboot — December 17

The user's revision-2 app USB repeatedly rebooted the XDJ-AZ after showing waveform/cues and before Play. This is a failed hardware test. Both attached catalogs pass authentication/integrity, and all 25 app audio files match the corresponding working Rekordbox audio. Revision 3 corrects three demonstrated analysis-header mismatches and removes a corresponding reader assumption; old stages cannot be republished. Root cause remains unconfirmed.

Both original PIONEER trees and the full app export were preserved. A hash-verified 12-entry/four-playlist diagnostic comparison was published only to the previously authorized disposable 5859028099, keeping its old export locally and in a hidden on-drive backup. NEVERMORE remained untouched. Independent SQLCipher and analysis/hash/path/reference checks passed on the destination. Writer/seek-timeline/EOF-cue regressions and both builds passed; the updated app installed and launched on CJiPhone. See [exact test order and recovery](XDJ_AZ_CRASH_20261217.md). No commit or push was performed.

### Round-1 hardware result / round-2 section comparison

User confirmed 03 and 01 worked; 02 and 04 rebooted. This isolates generated ANLZ from the working app catalog/reference-analysis combination and shows the revision-3 header corrections were insufficient. The post-hardware USB state was preserved with hashes. Eight one-song section comparisons were prepared, independently validated and published only to disposable 5859028099, retaining the previous comparison and original export in backups. See [test order and exact substitutions](XDJ_AZ_CRASH_20261217.md#hardware-results-and-section-isolation--round-2). No native app changes/build/install occurred in this round; no commit/push or writes to NEVERMORE.

Round-2 hardware feedback: 10 (reference), 12 (generated grid) and 13 (generated cues) worked; 11 (generated waveform group) rebooted the XDJ-AZ. Failure is now isolated to the waveform group or its timing interaction. Individual waveform tags remain under investigation using prepared playlists 14, 15 and 17. No claim of general grid/cue hardware compatibility or a fixed waveform exporter is made.

Round-2 follow-up: 14 (PWV4 alone) and 15 (padded generated waves) rebooted; 17 (three-band only) worked. Revision 4 corrects PWV4 energy-lane/range errors; regression tests and both builds pass, and the signed app installed. Five hash-verified cases now test the native corrected encoder and the user's proposed waveform-free USB fallback. Previous hardware state is preserved. No production compatibility or automatic AZ analysis claim is made; [round 3](XDJ_AZ_CRASH_20261217.md#pwv4-isolated--app-only-waveform-proposal--round-3) remains pending.

Round-3 feedback: 20/22 worked; 21 loaded with no waveform and is unsuitable; 23 loaded but its large scrolling waveform looked monochrome. Revision 5 separates RGB chroma from height, varies blue brightness, corrects three-band lane order and migrates old hardware-cache interpretation on read. Real tone/golden vector/cache regressions, writer tests and both builds passed; updated app installed. New cases 30–33 preserve the successful reference and previous generated baselines and compare PCM-derived versus hardware-band-derived output. Published payloads independently passed SQLCipher/section/hash validation. See round 4 in the investigation; hardware visual verification remains pending.

## Fixed-size progress / variable grid export fix — December 17

User requested reversing one-line progress font scaling and reported “Serialized grid differs” during export. USBOperationProgress now truncates at the tail without scaling/tightening; build/write text begins with `completed/total · title/path`. Full progress text remains in accessibility labels. Physical layout inspection was not performed.

A read-only copy of the current 1,546-track phone library reproduced 38 nominal-versus-median BPM mismatches, all on variable grids with correct serialized downbeat phase. Comparing those two scalar BPMs was invalid. Newly generated grids now validate each row's timing to the microsecond representation, hundredth-BPM quantization, sequential bar numbering, first/last beat coverage and extended endpoints/checksum. The final readback retains constant-tempo BPM and bar-phase checks while accepting legitimate variable-tempo medians. Source grids/cues are not retimed or modified to make validation pass. Errors name the track.

GridExportValidationTests passed complete staging of a variable-tempo PCM fixture, corruption/truncation rejection, and checks of all 1,542 valid positive-duration grids in the private phone snapshot (38 with differing nominal/median BPM). Existing writer/publication/rollback regressions and device/simulator builds passed. Four remaining phone tracks did not meet that grid-test selection; their export analysis path is unchanged. No USB was written. The phone status was busy=false before installation. Full-library audio export and further hardware checks remain outstanding. No commit/push was performed. Private snapshot retained in USB Diagnostics/Grid-validation-20261217; user metadata is not bundled in regression fixtures.

## USB-only roots / confirmed replacement

The user authorized resetting disposable 5859028099 and then requested drive-root-only selection with named confirmation before replacing conflicting DJ contents. Implemented volume-root/external/local/identity checks and a separate Write-to-USB replacement confirmation. Other Files locations are still visible in the OS picker but rejected by app policy. Initial physical selection failed because iOS omitted volumeIsInternal even though root/local/removable/UUID confirmed a genuine USB. Captured metadata now has a regression case. The corrected predicate accepted the drive: user-confirmed publication subsequently advanced from 67/1013 to 996/1013 files on 5859028099. Final destination verification was still in progress at that observation.

General confirmed replacement archives previous visible contents, including legacy PDB and old transaction artifacts, with a durable reset plan before the existing publication transaction runs. Recovery copies stay on USB and consume capacity; completed restoration/cleanup UI is outstanding. Existing 139-track/2.756 GB stage remains intact. Root-policy, archive/publication, identity pinning, simulator store replacement, transfer and conversion regressions passed. Both builds passed. NEVERMORE was inspected read-only for volume properties, with no USB writes. See USB_ROOT_SELECTION.md for details and limitations.

Final root-validation fix accepted the real iPhone facts (local/root/removable=true, internalDevice omitted, UUID matched). The actual app subsequently published to 5859028099 after the user's in-app confirmation, advancing from 67/1013 to 996/1013 files and then busy=false. No additional installation or relaunch occurred during that write. The final app success/error message is awaiting confirmation; idle alone is not being counted as successful destination verification. NEVERMORE remained untouched.

# Interrupted USB clearing and audio repair

The physical diagnostic run found 1,548 catalog tracks but only 844 direct Contents
entries. All 704 failures were ENOENT while hashing USB audio, and all were absent
from the independent directory listing. Missing names were the first contiguous
alphabetical range, followed by all 844 retained names. This is consistent with an
interrupted directory removal. The old replacement route erased the drive before
creating its export-transaction marker, so an interruption could leave the old
catalog referencing deleted audio with no resumable marker. A progress label was
not proof that deletion had not started.

The new replacement marker is persisted/synchronized before deletion and retained
through clearing. Its manifest and phase bind recovery to the same staged
candidate. Opening a marked drive avoids importing its incomplete catalog; paired
sync resumes clearing/publication first. The standard publication marker still
protects streamed copies, and both markers exclude clean comparison receipts.

Checksum-verified missing-audio repair preserves existing catalog/analysis files.
It first verifies a source for every absent manifest audio path, then copies only
missing files using bounded streaming and verifies each destination hash. Exact
bytes can come from phone audio or a retained candidate. UUIDs/hash-cache entries
only locate candidates; actual bytes must match. A failed/unavailable source stops
preflight without publishing guessed data. A later interruption resumes remaining
missing files without overwriting already present audio. This is recovery of a
known export's missing audio, not arbitrary-media corruption repair.

PairedUSBSyncTests now deletes a published audio file, restores it from the phone,
checks catalog and all PIONEER stamps/digests are unchanged, rejects unverified
repair, and simulates termination after deletion starts. A new LibraryStore must
skip inbound comparison of that incomplete catalog and resume its exact candidate.
A second fixture interrupts the publication phase after one audio file is copied;
resume preserves that verified file and its modification date instead of clearing
it again. Publishing-phase resume does not demand space for a second full payload.
The test also rejects a different replacement manifest, rejects a clean snapshot during
clearing, and retains existing paired/no-op/hardware-cue/selection regressions.
The signed iOS build and simulator regressions pass. Physical recovery results are
recorded separately after the final device run; arbitrary removal/drive failures
cannot be made atomic by Files and remain recoverable through the durable marker.

Physical recovery restored all 704 missing audio files on 5859028099 and verified
each destination against its original export SHA-256. The small recovery receipt
reports `restored: 704` and retained catalog/analysis. Inbound completion is checked
after that restored USB comparison; no additional full USB backup was created.

The physical inbound retry completed with 1,548 updated records, zero copied audio
files and zero failures; the independent Contents listing contained all 1,548 audio
files. The app remained running (peak RSS about 258 MB during this check).

The subsequent complete Library-to-USB publication finished at 2026-12-18
23:38:54 UTC with no error and an idle operation status (peak RSS 301,645,824
bytes). The final signed build was then installed and launched. The drive reopened
at 23:39:51 UTC; the final status at 23:40:14 was idle with zero deep checks and no
error. Volume-info/bookmark modification times establish that the drive actually
reconnected. The last outbound fingerprint (23:38:42) and comparison receipt
(23:38:54) stayed unchanged, and no staged-export pointer existed. This verifies a
physical unchanged reconnect without rebuilding or publishing another export.
The phone library still contained 1,548 tracks and 35 playlists.

Publication now reports an explicit final-validation phase instead of holding on
the last copied filename while checksums are read. The final iOS build passed and
was installed after the active USB operation became idle. Real power loss was not
induced on hardware; clear/publication interruption recovery is regression-tested
with disposable fixtures, while physical missing-audio restoration and both sync
directions completed on the device.

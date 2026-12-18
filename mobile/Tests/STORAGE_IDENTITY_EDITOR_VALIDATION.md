# Storage, audio identity and editor changes — 2026-12-18

## Storage findings and policy

A read-only inventory of the development iPhone found 35.29 GB in app support:
21.76 GB Audio, 11.52 GB across ten export candidates, and 1.97 GB hardware
waveforms. Library audio is preserved. The source audio included 7.73 GB WAV,
9.74 GB MP3 and 2.95 GB M4A, so audio alone was larger than a few gigabytes.

Automatic maintenance keeps only the current pending/interrupted candidate and
waveform files referenced by the library. It runs once per launch/reconnect cycle
and after inbound batches, rather than every reconnect poll. Compatible candidate
audio is a same-volume hard link to immutable library audio. Existing retained
copies migrate only after verifying their manifest checksum against the source;
an atomic local rename swaps the duplicate for a shared link. Deleting either
candidate name cannot delete the surviving library name. Required format
conversions remain temporary independent audio. Successful publication removes the
candidate before saving local sync receipts, preventing a nearly-full phone from
retaining a completed export after a receipt-write failure. Failed writes retain
one candidate for resume. A small maintenance report records pruning/migration.

USB publication streams individual files into their final directories, with the
catalog last. It does not rename a whole Contents/PIONEER directory through an
iOS Files provider. A matching old interrupted directory candidate migrates one
file at a time. File checksums, transaction ownership, resume and rollback remain
validated. Unknown/internal/provider-reported capacity values cannot reject an
external USB; physical capacity checks are used only when the volume is positively
identified as external/local and not a provider path. Actual write errors remain
errors, rather than being suppressed or claimed to be successful writes.

Sync Manager → iPhone Storage shows audio, candidate and hardware-waveform sizes,
and can remove unused temporary data. Library audio and metadata are not pruned.
Displayed candidate sizes are logical bytes: shared links do not consume a second
physical copy. A converted source can still require temporary extra space.

## Duplicate validation

AudioToolbox streams encoded audio packets into a versioned SHA-256 identity,
including codec format, decoder cookie and gapless/trim information. Artist/title,
artwork and ordinary container tags are excluded. Raw checksums remain in use for
copy integrity, approval freshness and conversion origins. Cached identities are
keyed by raw file checksum. USB detection, USB import and file/folder import all
use the same payload identity when byte hashes differ. Existing multiple records
choose a prepared canonical match instead of creating another import. A title or
duration match is never sufficient to merge tracks. Different encodings/masters
are not perceptually merged; this is not an acoustic fingerprinting algorithm.
Existing unverified library duplicates are not automatically deleted.

## Editor

One shared slot palette drives hotcue pads and waveform lines/triangles. The
44-point overview scrubber is above a 240-point detail waveform. Header artwork,
track/artist, BPM/key and information control are grouped together. Preliminary BPM estimates
remain marked. CUE returns and pauses at the named Main Cue, otherwise the earliest
memory cue or track start. Holding CUE offers Set cue here, which replaces only
the previous Main Cue. Imported memory cues and all hotcues remain intact.
Select All/Deselect All affects visible track/search results, preserving selected
tracks outside the current filter. The USB track picker also has Select All.

## Validation and follow-up

StorageAndAudioIdentityTests covers metadata-only WAV/MP3/M4A changes, different
payload rejection, USB and local import reuse, shared inodes, legacy candidate
migration, stale candidate pruning, post-publication cleanup and primary cue
replacement without losing imported memory/hot cues. WriterTests covers complete
publication, legacy partial resume, rollback, source preservation and binary
catalog/analysis checks. Device and simulator builds are required after changes.

Physical follow-up: retry writing the 256 GB USB with a nearly-full phone, inspect
Settings after storage accounting refresh, and check the new editor gestures and
colors on both iPhone and iPad. Directory-provider buffering is outside app control;
no successful write is asserted without final checksum verification. Existing
OneLibrary-only and model/firmware compatibility limits still apply.

## Development-device cleanup verified

After installing the signed build on CJiPhone, the maintenance receipt reported:

- Export candidates: 11,521,250,543 → 584,565,719 logical bytes.
- Hardware waveform caches: 1,970,369,248 → 857,938,448 bytes.
- 26 retained candidate audio files migrated to shared source links.
- A second inventory measured app-support logical contents at 23.24 GB, down
  from 35.29 GB. All 1,581 Audio files remained, totaling the same 21.764 GB.

About 12.05 GB of obsolete candidate/cache files were removed; shared retained
links additionally avoid retaining independent audio copies. These measurements
are file logical sizes, not an assertion about when iOS Settings refreshes its
allocated-space accounting. Writing the user's 256 GB USB and touch/UI behavior
remain physical follow-up checks; no full-device write result is inferred merely
from a passing local test or a successful app installation.

## Floating-point headroom conversion root cause

A subsequent real-device retry reached a valid float WAV containing 114 samples
above integer full scale. An independent RIFF/IEEE-754 reader measured peak
1.103135824 (19,461,088 samples, no nonfinite values). The earlier converter
incorrectly rejected this legitimate floating-point headroom. No filename-specific
exception or bypass was added.

PCM conversion now scans the complete signal in bounded buffers, then applies one
linked, constant gain to all frames/channels when needed to fit 24-bit integer PCM.
Normal in-range sources retain unity gain. Over-range sources preserve dynamics,
rate, channels, frame count and cue/grid timing; no per-block normalization or hard
clipping is used. This private fixture requires -0.85258 dB. Sparse NaN/Inf samples
are explicitly counted and replaced by silence in the export copy, with a persisted
conversion report; heavily/wholly nonfinite audio is rejected before output instead
of producing a misleading silent export. Conversion records survive restart and
are available under iPhone Storage → Last export audio adjustments. Converted
waveforms regenerate from the adjusted finite signal. Library originals remain
unchanged.

PCMConversionTests now verifies normal and over-range sources, a late peak forcing
the same attenuation at the start of the track and in both channels, sparse NaN/Inf
repair/reporting, corrupt-signal rejection, target protection and partial cleanup.
The private affected source passed whole-track source-hash, frame/rate/channel,
24-bit sample accuracy (maximum error 5.96e-8), cue/grid and conversion-origin
checks. No private audio is bundled or committed. Hardware output checks and the
full 256 GB USB retry remain follow-up validation; this is not inferred from the
private-file test alone.

## Combined metadata/conversion and deletion regressions

Validated converted-payload identities and original-byte origins are recorded in a
local cache before publication. A later tag-only change to the converted USB file
can therefore reuse its original float/gain-adjusted library source even though
the phone and USB audio formats differ. The app verifies the exported packet
identity against its local conversion record; it does not trust a changed file's
origin string alone. Accepted tag-only byte-size changes also remain a silent
no-op when the audio payload matches the known published payload.

Explicit library deletions now unlink app-owned audio only after the library JSON
is saved and no surviving track references that filename. Playlist-only removal
retains audio. Existing unreferenced audio and unverified duplicates are not
mass-deleted by temporary maintenance. Tests cover shared-reference preservation,
actual last-reference removal, retagged normalized 24-bit export → original float
source matching, and no redundant rewrite after accepting metadata-only changes.

The conversion-origin registry preserves multiple verified source hashes for an
identical exported payload, since distinct float masters can quantize to the same
24-bit bytes. Metadata matching requires the declared original to be one of those
locally verified origins; a last-writer-wins cache cannot redirect the import to
another source. Regression assertions cover both this collision and rejection of
an unknown original hash, while retaining compatibility with an exact matching
legacy single-origin record.

## Active-candidate URL identity regression

The first full 1,548-track physical preparation passed the headroom conversion
but exposed a cleanup bug: the new candidate folder was deleted while its saved
pointer remained, with no new outbound completion receipt. Comparing URL objects
allowed file-style versus directory-style URLs (and parent path aliases) to be
mistaken for different folders. Cleanup now compares canonical resolved directory
paths, verifies the active path belongs to the owned cache, and never prunes that
path. Regression coverage preserves the candidate through an aliased parent and
both explicit directory and file-style URL forms.

The ready pointer is now published only after cleanup has verified the candidate
manifest still exists. A changed/missing candidate produces an explicit error
rather than silently ending sync. Operation status includes errors and remains
busy through paired-job routing/validation gaps, and manual Sync uses that same
busy state to prevent concurrent starts. Foreground sync holds an app-wide idle-
timer lease and restores the previous state afterward, so automatic screen lock
does not suspend a long foreground export. Manual locking/background suspension
still follows iOS policy; no lockscreen bypass is attempted.

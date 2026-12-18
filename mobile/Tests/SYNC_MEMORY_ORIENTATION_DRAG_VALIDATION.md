# USB copy memory, portrait Export, and stable card drags

2026-12-18. The user reported a return to the Home Screen during USB writing.
The last durable status was 240/10,265 files, in Contents audio publication. The
process was no longer present. The device exposed no new matching crash/jetsam
report at inspection time; older reports do not establish this termination's
cause. Do not claim a confirmed physical crash diagnosis from those old reports.

A separate, reproducible writer defect was found: FileHandle chunk reads/writes
in one long-lived worker had no inner autorelease pool. WriterMemoryTests copies
a generated 256 MiB file in 512 KiB chunks, measures peak resident-memory growth,
and independently hashes its output. The pre-fix executable failed the 64 MiB
memory-growth assertion. The fixed executable passed with 180,224 bytes growth
in the first simulator run. This confirms the allocation-growth defect and fix,
not the still-unavailable physical termination reason.

USB copying now drains temporary objects per chunk, and publication/validation
also drain per file. File fsync, checksum checks, atomic per-file rename, catalog
last, and ownership markers remain unchanged. Operation status records peak
resident bytes for the next physical run. Completed-candidate deletion also runs
off the main actor so clearing thousands of local files cannot block card/transport
interaction. A matching interrupted candidate is
resumed before importing USB changes; unmatched interrupted transactions are
preserved and reported. PairedUSBSyncTests adds partial-audio publication followed
by resume, verifying phone data stays unchanged and the marker clears only after
success. Existing publication/resume/rollback readback tests remain relevant.

Export mode restricts the app orientation mask to portrait and requests portrait
geometry when entering the mode, including from landscape Practice. Practice
keeps portrait/landscape support. iPad requires a full-screen app to honor this
orientation policy, so UIRequiresFullScreen is enabled; split-view support is
not offered with this policy. Rotation while sheets are presented and actual
phone/iPad behavior remain physical interaction checks.

Card drags use global screen coordinates; the old local coordinate space moved
with the dragged content, creating feedback during slow movement. Drag updates
disable implicit animation, with spring reset only on release/cancel. Stepwise
math tests verify continuous upward/downward offsets, direction guards and limits.
Physical frame pacing still requires review; tests do not establish measured FPS.

## Continuous transforming card

The detached mini-player and release-time editor swap exposed the list beneath
the raised preview. Workspace now has one persistent card host in both states. Its opaque bottom-anchored reveal grows continuously from 142 points to
the available height, corners interpolate, and preview/editor layers blend as
progress changes. The full editor remains mounted with a fixed layout, avoiding
native waveform resizing on every gesture event. There is no release-time host
or editor-state replacement and no exposed list area beneath the lifted preview.
The reverse gesture uses the same reveal. Screen-coordinate gestures and animated
reset transactions remain; editor controls activate after expansion commits; hit-testing stays stable during each drag. Metadata form
scrolling is preserved except header drags. The editor flushes autosave before
committing a collapse; failed saves retain the expanded state. Expensive editor
waveforms/analysis are inactive when fully collapsed. Expansion regressions cover
halfway progress in both directions and endpoint clamping. Visual continuity and
frame pacing remain physical checks; no automated touch/FPS result is claimed.

## Physical full-sync result

The updated memory/resume writer installed/launched on CJiPhone and resumed the
interrupted 10,265-file export. Observed checkpoints included 217, 588, 1,471,
5,232, 6,407, 7,899, 9,391 and 10,259 files. Peak resident memory held at
210,354,176 bytes from the audio phase through final verification. The operation
finished idle without an error; a fresh last-outbound fingerprint was saved at
2026-12-18T21:59:50Z, and the pending-candidate pointer was removed. This verifies
full publication/readback and successful local finalization on the physical USB
without another crash in this run. XDJ playback is a separate hardware check.

The continuous-transform card was built while that transfer ran; installation
was deferred until the completion record and idle state were confirmed.

Final validation: WriterMemoryTests, WriterTests, PairedUSBSyncTests and
StorageAndAudioIdentityTests passed. Signed iPhone and arm64/x86_64 simulator
builds passed with the final persistent-card implementation and off-main cleanup.
The final app installed and launched on CJiPhone after USB completion. Automated
interaction was blocked by the native Computer Use pipe failing to start, so the
card's visual/gesture feel and orientation behavior remain manual checks.

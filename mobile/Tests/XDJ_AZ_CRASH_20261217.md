# XDJ-AZ track-load reboot investigation — December 17, 2026

The user reports repeatable XDJ-AZ reboots immediately after loading tracks from the iPhone export, before pressing Play. Playlists, track titles, waveforms and cue positions briefly appear. Hardware playback has **failed validation**. Software parsing success is not proof of hardware compatibility. The precise reboot trigger is not yet established.

## Preserved evidence

- Working Rekordbox drive: NEVERMORE, FAT32, volume UUID `CAF87156-8912-3A68-B52F-1A3CD10E100B`; 1,583 OneLibrary tracks. No writes were made to this drive.
- Disposable app drive: 5859028099, FAT32, UUID `B26CAEEC-A217-3C82-8382-C6D64B95885F`; 25 AAC tracks, 75 ANLZ files, export manifest revision 2. All 101 original manifest files were backed up and hashes verified before publication of any diagnostic candidate.
- Private snapshots: `~/Library/Application Support/Recordbox Development/USB Diagnostics/AZ-crash-20261217/`. Includes both PIONEER trees, authenticated/decrypted catalogs, analysis inventories/headers, full original app audio, original manifest, publication journal and matched-audio report. No user media is bundled in the repository.
- The user described firmware as the second-most-recent update; exact installed version remains unconfirmed. No firmware update was performed.

Both original catalogs authenticate with the native OneLibrary reader and pass SQLite integrity checks. All 25 app audio files match the corresponding NEVERMORE files byte-for-byte; unsupported/damaged copies are therefore not established as the cause. No hardware crash dump was obtained.

## Concrete writer discrepancies

| Field | Original app export | Matched/reference Rekordbox export | Correction |
|---|---|---|---|
| AAC PVBR trailing word, offset 1616 | Decoded sample count | Zero for all 361 reference AACs (also reference PCM/FLAC) | Zero for non-MP3; MP3 uses encoded packet count × samples per packet |
| PQT2 offset 48 | App's chosen downbeat row index | Zero in all 1,581 extended reference grids | Leave zero; remove the reader's invented origin interpretation |
| DAT memory PCOB offset 20 | Always `0xffffffff` | Last memory index: count minus one; `0xffffffff` for empty lists | Write count minus one; hot list keeps sentinel |

These are demonstrated format differences, **not a demonstrated firmware crash cause**. MP3 generated seek sample counts independently match two real Rekordbox MP3 references. No new claim is made about full VBR seeking: existing compatible source analysis remains preferable.

PQTZ beat numbers identify bar phase. Serialized hardware data need not retain which equivalent four-beat bar the user chose as local absolute beat zero. Readback now compares the timing of equivalent downbeats rather than writing that private identity into an undocumented field. Local manual grid storage remains unchanged.

Writer revision 3 includes these corrections. Revisions 1 and 2 are rejected for new publication, but remain readable for matching/recovery. Generated waveforms, hot-cue loading, cues at encoded endpoints and hardware stability still require physical verification.

## Controlled diagnostic USB

The disposable drive now has 12 entries: four variants of the **same three byte-identical AAC tracks** (Damage, Get Lucky, Golden). Each variant has distinct track IDs, audio paths and path-derived ANLZ locations. No legacy PDB was added. Only three demonstrated ANLZ fields differ between the prior generated analysis and the corrected analysis. Reference ANLZ sections are byte-identical to NEVERMORE apart from rewritten PPTH paths.

| Playlist | Analysis | Catalog fields | Hot-cue autoload |
|---|---|---|---|
| 01 Reference analysis | Rekordbox | App | On |
| 02 Corrected generated analysis | App with the three header corrections | App | On |
| 03 Reference analysis and metadata | Rekordbox | Rekordbox track metadata, mapped into the existing catalog's name/artwork IDs | On |
| 04 Corrected - hotcue autoload off | Same as 02 | App | Off |

The common catalog is still app-created. Playlist 03 is not an untouched vendor-exported USB: IDs/paths and foreign key references necessarily change. Comparing 01 and 03 helps isolate track metadata; it does not isolate catalog layout or encryption. Different playlist results are diagnostic evidence, not proof of a single cause.

### Hardware test order

1. Safely move 5859028099 from the Mac to the AZ. Choose **03 Reference analysis and metadata**, load Damage, wait, then press Play if it remains stable. If it reboots here, stop and report **03 failed**; generated-analysis corrections alone are insufficient.
2. If 03 works, test the same song in **01 Reference analysis**.
3. If 01 works, test **02 Corrected generated analysis**.
4. If 02 reboots, test **04 Corrected - hotcue autoload off** once. A 02/04 difference implicates the loading path for hot cues, without proving whether cue serialization or another interacting field is responsible.
5. Report playlist, song, whether it loaded, whether it played, and whether the reboot happened before Play. Only after successful loading/playback should cue jumps, seeking and remaining songs be tested.

No need to repeat the same failing case across every track. Keep NEVERMORE unchanged as the working control. Do not sync this diagnostic catalog back into the phone library or use it for performance. The manifest uses `hardware-crash-diagnostic-unverified`, so ordinary stage validation rejects it.

## Recovery

The old app export remains both in the private snapshot above and in the USB's hidden `.recordbox-before-diagnostic-20261217/` directory. ALPHATHETA REC and unrelated roots were preserved. Publication used a fully copied/hash-verified hidden next tree before swapping only Contents, PIONEER and the exporter manifest. A local `publication-journal.json` records the exact completed steps. No filesystem-wide format/erase was used.

To restore, eject from the AZ, reconnect the disposable drive, verify its UUID, preserve hardware results and the diagnostic export, then restore **all three** original Contents, PIONEER and manifest together from the verified backup. Do not combine a catalog from one variant with another's analysis/audio tree. This is a developer recovery procedure; no completed-export rollback UI is claimed.

## Software validation

- PlaybackAnalysisExportTests: codec-specific seek fields, MP3 packet alignment, reserved-grid-field handling and memory/hot list headers; matched real AAC and two real MP3 reference timelines.
- WriterTests: manual bar phase, generated ANLZ/cues, catalog/artwork, ordered/duplicate playlists, publication, interrupted resume/rollback, and rejection of revision 1/2 publication.
- CueExportTests: EOF cue boundary and invalid cue/loop rejection.
- Diagnostic candidate and installed USB: independent SQLCipher authentication and SQLite integrity, 12 tracks/4 playlists, every payload hash, path/envelope/count checks, no dangling name/art references, reference-section preservation and identical audio across variants.
- Signed physical-device and simulator builds passed. Updated app installed and launched on CJiPhone. These results do not establish that the AZ reboot is fixed.

Tools: `Tools/prepare_az_crash_comparison.py` creates a **new local** candidate from preserved snapshots; `Tools/validate_az_crash_comparison.py` independently inspects it or the published USB. Native encryption is performed by a temporary harness using OneLibrary.encode, while independent validation uses the development-only SQLCipher library. Neither desktop dependency is added to the mobile runtime.

Format references: [Deep Symmetry ANLZ](https://djl-analysis.deepsymmetry.org/rekordbox-export-analysis/anlz.html), [independent pyrekordbox structures](https://github.com/dylanljones/pyrekordbox/blob/master/pyrekordbox/anlz/structs.py). Unknown fields remain incompletely documented; no arbitrary values should be invented for private app state.

## Hardware results and section isolation — round 2

User reports **03 and 01 worked; 02 and 04 rebooted the AZ**. Thus the app-created catalog/audio path works with reference ANLZ in these cases, while the corrected generated ANLZ fails even with hot-cue autoload disabled. Revision-3 header corrections did not resolve the failure. This narrows the remaining defect to generated analysis or an interaction among its sections; it does not establish that cues are harmless, since cues are still parsed with autoload off.

For Damage, the generated PWV3/PWV5/PWV7 detail has 24,045 entries versus 24,054 reference entries (nine 150 Hz entries / 60 ms shorter). The reference grid has 327 beats versus the generated 326. The generated PWV4 color-preview encoding also differs substantially from the reference. Neither count differences nor preview encoding are yet proven to cause the crash. No production writer change is being declared a fix on this evidence.

The current post-hardware USB trees (128 files including files added by hardware) were copied and hash-verified into `USB Diagnostics/AZ-round1-hardware-results-20261217/`. Its hardware-result JSON records the user's report. The prior comparison remains in the on-drive hidden `.recordbox-before-sections-20261217/`; the initial original export remains in `.recordbox-before-diagnostic-20261217/`.

A second local candidate, `Export Candidates/AZ-section-comparison-20261217/`, was built from the first round's working reference-analysis/app-metadata control. All eight entries contain the same byte-identical Damage audio, with normal hot-cue autoload enabled. Unique audio/ANLZ paths and track IDs are used. The following are section substitutions; unrelated sections and PMAI fields are preserved byte-for-byte except path/length bookkeeping.

| Playlist | Only change from reference control |
|---|---|
| 10 Reference control | None beyond unique IDs/paths |
| 11 Generated waveforms | PWAV/PWV2–7/PWVC replaced with corrected-round-1 generated bytes |
| 12 Generated grid | PQTZ/PQT2 replaced; PSSI omitted because it refers to the old grid |
| 13 Generated cues | PCOB/PCO2 replaced |
| 14 Generated color preview | PWV4 alone replaced |
| 15 Generated waves - reference length | Same waveform replacement as 11, but PWV3/5/7 repeat the final generated sample to match reference counts; no time stretching |
| 16 Reference without phrases | PSSI alone omitted; control for playlist 12's omission |
| 17 Generated 3-band only | PWV6/PWV7/PWVC replaced |

**Next hardware test:** start with 10. If it reboots, stop: the working control did not reproduce. Otherwise test 11, 12 and 13, one load each, and report load/play/reboot results. The remaining cases are prepared for follow-up isolation. If 12 fails, 16 separates missing phrase data from grid substitution. If 11 fails, 14 isolates the color overview, 15 probes detail-length differences, and 17 isolates modern three-band output. No need to repeat a failing load across multiple tracks.

The new scripts `Tools/prepare_az_section_comparison.py` and `Tools/validate_az_section_comparison.py` prepare local output and independently verify encrypted SQLCipher catalog integrity, eight ordered playlists/identical-audio entries, all payload hashes, exact section substitution/preservation, paths, waveform sizes and padding. Checks passed both locally and after publication to disposable 5859028099. Publication used a verified hidden next tree and a journal before swapping only the same three owned roots. NEVERMORE was not written. No mobile app source changed in this round, so the installed revision-3 app/build remains the previous one. Hardware resolution remains outstanding.

## Round-2 hardware result: waveform group isolated

User reports **10, 12 and 13 worked; 11 rebooted the XDJ-AZ**. The reference control reproduced. In this same-audio comparison, generated grids (with stale phrase data omitted) and generated cues loaded successfully, while replacing the waveform group alone triggered a reboot. This isolates the failing group to PWAV/PWV2–7/PWVC or their interactions with the reference timing; it does not establish which individual tag is responsible or validate all generated grid/cue cases. No writer fix is claimed.

Next prepared tests: **14** replaces PWV4 alone, **15** replaces the waveform group but matches reference PWV3/5/7 frame counts by padding the last generated entry, and **17** replaces only PWV6/PWV7/PWVC. These distinguish color-preview encoding, detail length, and three-band data. One load per playlist is sufficient. The disposable USB is already prepared; no additional USB writes, mobile source edits, builds or installation were needed for this result.

## PWV4 isolated / app-only waveform proposal — round 3

User reports **14 and 15 rebooted; 17 worked**. Replacing PWV4 alone is sufficient to reproduce the crash in this comparison. Generated three-band sections load; padding detail counts did not prevent the failure when the bad PWV4 remained. This does not rule out additional defects elsewhere, but identifies PWV4 as a demonstrated failing section.

Inspection found the native exporter treated six PWV4 lanes as RGB plus repeated 0–255 peaks. The format documentation instead describes energy/whiteness and frequency-band heights. Across all 1,581 preserved Rekordbox previews, lanes 2, 3, 4 and 5 never exceed 127 (the first two lanes can reach 255). The legacy generated preview exceeded those bounds.

Revision 4 uses a dedicated `colorPreviewColumn` encoder: bounded seven-bit low/mid/high heights, a lower-frequency envelope, and approximate peak/whiteness channels. The reference blue/whiteness algorithm is not fully known, so this is not a proprietary-algorithm match. Existing native waveform sections remain preferred. Publication of revision 1–3 candidates is blocked, while they remain readable for recovery/matching. Tests cover silence, nonwhite band-dependent columns, height ranges, independent reader color bounds and old-stage rejection. Native writer regressions, simulator and signed device builds pass. The revision-4 app installed on CJiPhone. Hardware success is not yet established.

The user proposed keeping waveforms app-only. Recommended interim behavior is to keep app-generated visualization cached locally and preserve any existing native USB waveform sections. A waveform-free new export still needs validation before offering that default; checking this is not the same as deleting reference waveforms. The current app UI has not yet gained a validated app-only export mode.

Post-test round-2 payloads (90 files) were preserved with hashes under `USB Diagnostics/AZ-round2-hardware-results-20261217/`. Round 3 is prepared locally under `Export Candidates/AZ-preview-comparison-20261217/` and published only to disposable 5859028099. Prior roots remain in `.recordbox-before-preview-20261217/`, with a local step journal. NEVERMORE was not written.

| Playlist | Contents |
|---|---|
| 20 Reference control | The previously working reference analysis with app metadata |
| 21 Grid and cues - no waveforms | Corrected-round-1 generated analysis with every waveform tag (PWAV, PWV2–7 and PWVC) omitted; audio, PVBR, PQTZ/PQT2 and cues retained |
| 22 Corrected color preview only | Reference analysis with PWV4 replaced by the new native encoder's output |
| 23 All generated - corrected preview | Full generated analysis with only PWV4 corrected |
| 24 All generated - no color preview | Full generated analysis with only PWV4 omitted; other waveform formats remain |

**Next test:** confirm 20 loads. Test 21 for the app-only waveform proposal and 23 for the full corrected exporter. If 23 fails, 22 isolates whether the new preview alone still fails; 24 tests omission of PWV4 without dropping the working waveform formats. One attempt per case is enough. Track audio and catalog metadata are identical across variants except unique IDs/paths.

The candidate's corrected PWV4 bytes were produced by the actual Swift encoder (`Tools/CorrectPreview.swift` development harness), not a second Python implementation. Independent SQLCipher and Python checks passed locally and on the destination: five ordered playlists/identical-audio entries, all hashes/paths, exact section preservation, height bounds, and complete removal of waveform tags in 21. The waveform-free 2EX deliberately contains only a path envelope; device handling remains an explicit test. No assertion is made that the AZ will automatically generate replacement waveforms.

Tools: `Tools/prepare_az_preview_comparison.py`, `Tools/validate_az_preview_comparison.py`, `Tools/publish_az_diagnostics.py`. The publisher is hard-bound to the disposable volume UUID, verifies the current payload against a preserved snapshot, stages and hashes the next payload, retains old roots and journals swaps. It never formats the volume. It is a developer diagnostic, not a new production publication flow. Temporary harness executables are compiled from the native sources plus `CorrectPreview.swift` or `EncodeDiagnosticCatalog.swift`; no desktop dependency is introduced to the app.

Interpretation references: [PWV4 energy lanes](https://djl-analysis.deepsymmetry.org/djl-analysis/track_metadata.html), [Beat Link waveform preview reader](https://github.com/Deep-Symmetry/beat-link/blob/main/src/main/java/org/deepsymmetry/beatlink/data/WaveformPreview.java). Hardware internals are unknown; range violations and layout errors are demonstrated, but the precise firmware exception is not available.

## Scrolling color follow-up — round 4

User reports **20 worked, 21 loaded without any visible XDJ waveform, 23 worked but the large scrolling waveform was a single color, and 22 worked with better-looking waveforms**. The waveform-free fallback is rejected as insufficient for this use case. Revision 4's corrected PWV4 no longer reproduced the load reboot in these cases; this is limited hardware feedback, not a production-compatibility claim. The XDJ RGB/3Band/Blue setting and the single color were not supplied.

The previous generated PWV3 always encoded intensity 7 (constant whiteness); the reference varied over all eight intensities. Generated RGB components were absolute envelope values, while waveform height was already encoded separately, producing weak/dark chroma. Native PWV6/PWV7 lane order is **mid, high, low**; the reader and generator incorrectly treated it as low, mid, high.

Revision 5 retains the corrected seven-bit PWV4 preview. RGB detail now normalizes spectral balance independently from height, using modest contrast before three-bit quantization. Blue detail/overview intensity varies with high-frequency energy. Three-band read/write uses the documented lane order. These are approximate visual mappings, not a Rekordbox algorithm match. New hardware caches have a `bands-v2-` filename prefix; old hardware-cache lanes rotate on read without rewriting the file. Audio-derived waveform caches keep their existing semantics/format. Existing original USB analysis sections remain preserved where available. Revision 1–4 stages cannot be republished; they remain readable for matching/recovery.

WaveformColorExportTests passed on generated PCM containing separate 100 Hz, 1 kHz and 8 kHz tones. Their exported RGB values were [7,3,0], [0,7,2] and [0,1,7], with blue intensities 0,4,7. The tests also cover native-format golden lane vectors, semantic roundtrip, unchanged audio-cache decoding, legacy hardware-cache interpretation and amplitude-independent chroma. Writer regressions and both builds passed. The signed revision-5 app installed on CJiPhone.

Post-hardware round-3 trees (57 files) and the user's results were preserved under `USB Diagnostics/AZ-round3-hardware-results-20261217/`. The next candidate is `Export Candidates/AZ-color-comparison-20261217/`, published only to disposable 5859028099. Its previous roots remain in `.recordbox-before-color-20261217/`, with a local publication journal. NEVERMORE was not written.

| Playlist | Scrolling waveform source |
|---|---|
| 30 Rekordbox detail control | The previously successful 22 analysis, with reference detail and corrected PWV4 |
| 31 New colors - audio analysis | Current native generator from the actual AAC's decoded PCM |
| 32 New colors - hardware bands | Current native generator from reference PWV7 decoded into semantic frequency bands |
| 33 Previous generated baseline | Previously successful but single-color 23 analysis |

Only the waveform sections change in 31/32; audio, cue/grid/seek sections and app metadata follow the working generated baseline. The native Swift harness emits the exact current generator's sections. Independent validation passed on local and published payloads: SQLCipher integrity/authentication, four identical-audio entries, ordered playlists, every hash/path, exact waveform substitution and unrelated-section preservation, bounded preview heights and chroma/height fields. Both generated versions use all eight blue intensities and many RGB values (144 and 162 distinct visible RGB triples). Those metrics do not prove the XDJ will render them well.

Next test: compare the large scrolling waveforms in **30, 31 and 32 under the same XDJ waveform setting**. 33 is available as the prior baseline. Report load/play stability and whether frequency-dependent color is visible. Testing RGB and 3Band separately would distinguish their different encodings. No production safety gate is removed.

New tools: `GenerateWaveformColorComparison.swift`, `prepare_az_color_comparison.py`, `validate_az_color_comparison.py`. Format interpretation follows the [ANLZ reference](https://djl-analysis.deepsymmetry.org/rekordbox-export-analysis/anlz.html), including mid/high/low native ordering and separate packed RGB/height fields.

## Preferred visual baseline

User prefers **30**, describing bass in red, instruments in green and vocals in blue. Treat 30's original Rekordbox detailed RGB waveform as the visual reference. This is a low/mid/high frequency visualization, not instrument/vocal stem classification; vocals and instruments overlap frequency bands. No explicit load/stability results for 31/32 were supplied with this preference, so do not infer additional hardware validation.

Inspection confirms the writer preserves original source waveform sections when matched source ANLZ is available, while allowing grid/cue changes through their existing serialization path. The on-device hardware cache currently stores semantic three-band bins, not the original detailed RGB sections. Consequently, a fresh export without the original ANLZ source can regenerate only an approximation; it cannot reproduce 30 byte-for-byte from that cache. Retaining original detailed RGB analysis locally for later disconnected exports remains outstanding. Do not describe generated RGB as equivalent to the preferred reference. No USB or native-source changes were made to record this preference.

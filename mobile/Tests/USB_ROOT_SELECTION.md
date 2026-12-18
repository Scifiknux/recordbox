# USB root selection and confirmed replacement

USB connection and export now accept a verified external volume root. Music import remains a separate workflow that can use local/cloud/provider files.

The system Files picker still presents directories from multiple locations. The app validates the returned URL after selection; it does not claim to remove those locations from Apple's picker. It requires a directory, no root symlink, a volume-root indication or equality with the volume URL, local media, a nonempty volume UUID and no ubiquitous/cloud indication. Internal storage is rejected. Positive external evidence is either `volumeIsInternal == false`, or an omitted internal flag together with removable/ejectable media. Read-only drives can be opened, but cannot be export destinations. Unknown volume identity/classification is rejected.

The physical iPhone initially rejected 5859028099 because Foundation omitted `volumeIsInternal`. Captured facts confirmed root=true, local=true, removable=true, ejectable=false, ubiquitous=false, readOnly=false and the expected volume UUID. The predicate now accepts that positively identified removable case. Regression fixtures cover this platform behavior and still reject internal/cloud/network/subfolder/unknown/symlink selections. macOS read-only inspection accepted the working NEVERMORE root without writing to it. The final iPhone selection was accepted: the app subsequently began the confirmed export to 5859028099, with observed progress advancing from 67/1013 to 996/1013 files. Final export verification is tracked separately.

Public volume properties identify external/removable storage, not a guaranteed physical USB bus. A card reader or another qualifying external volume may also qualify. No private entitlement, USB driver or provider-name heuristic is used. Files-provider metadata that cannot establish the classification is refused. The latest facts are saved only in the app's private `usb-root-inspection.json` for troubleshooting.

## Write workflow

1. Open the USB drive itself under Locations; selecting PIONEER/Contents or a nested folder is rejected.
2. Build a staged export, or retain the existing validated stage.
3. Select **Write to USB**. The connected root is reused when available; otherwise grant access through Files.
4. A confirmation names the actual volume and explains that its existing root contents will be replaced, with old contents retained in a hidden recovery directory.
5. On confirmation, the app rechecks the volume identity and read-only status. It validates staged hashes and provider-reported capacity, then rechecks identity immediately before any move.
6. Existing visible contents and owned interrupted-export artifacts move to `.recordbox-reset-<UUID>/`. A durable `.recordbox-test-reset.json` plan allows interrupted moves to resume. Conflicting or unexpected recovery state stops the operation without deleting data.
7. The existing publisher copies into the now-empty visible root with its checksum/transaction/resume protections. Existing native libraries are archived rather than merged; the new catalog is OneLibrary only.

**Resume interrupted export** is separate and requires the exact matching transaction/candidate. It does not authorize replacing a completed library. The completed-replacement recovery copy and prior hidden recovery directories remain on the USB, so they still consume space. This operation is not filesystem formatting or permanent erasure. A provider can omit/overstate capacity; actual copy errors remain possible and retain the stage/journal. A completed recovery restore/cleanup UI is still outstanding; manual recovery is described below.

The user's current staged candidate was read-only inspected: 139 tracks, two playlists, 2,756,533,419 payload bytes. It was not rebuilt or deleted during this change. The earlier concern about a roughly 22 GB entire phone collection does not apply to this selected candidate.

## Recovery

For an interrupted reset, choose the same drive and confirm replacement again; the plan resumes missing moves. If both the source and archived copy of an entry exist, it stops for manual review. For an interrupted write, use Resume interrupted export with the retained candidate. Neither path deletes the local audio library or cues.

For manual restoration of a completed replacement, preserve the current new export first, then restore the original entry names listed in the selected recovery directory's RESET.json to the drive root. Restore PIONEER, Contents and any original manifest together. Recovery copies are hidden in Files and may require a filesystem browser that can show hidden entries; no completed-restore button is advertised. Do not perform restoration on a live player or mix analysis/catalog/audio from different generations.

## Verification

- USBRootPolicyTests: external roots accepted; local/internal/cloud/network/subfolder/unknown-media/missing-identity/symlink cases rejected; read-only state retained; real captured iPhone metadata accepted.
- TestUSBResetTests: previous audio/catalog/recordings retained, hidden system directories kept, interrupted moves resumed, conflicts rejected, new export published with source hashes, and general confirmed archival of unmarked/legacy/partial-export contents.
- USBReplacementStoreTests on iOS Simulator: mismatched drive identity blocks mutation; confirmed replacement preserves a legacy catalog and publishes a new catalog; phone cues unchanged; default connection rejects local storage.
- TransferStoreTests and ConversionSyncTests passed using explicit isolated test inspectors. Production defaults still use actual volume metadata.
- Device and simulator builds passed. The automated tests did not write to a physical USB. After installation, the user selected/confirmed 5859028099 in the app and publication advanced to 996/1013 files, then returned to idle. The app's final success/error message is awaiting user confirmation. NEVERMORE was inspected read-only only. No commit/push was performed.

References: [Apple directory access](https://developer.apple.com/documentation/uikit/providing-access-to-directories), [volume root](https://developer.apple.com/documentation/foundation/urlresourcekey/volumeurlkey), [volume status](https://developer.apple.com/documentation/foundation/urlresourcevalues).

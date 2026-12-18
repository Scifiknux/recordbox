# Full USB backup storage policy

Full-USB backup creation is removed from normal confirmed export/replacement. The drive identity and staged checksums are validated before the user-confirmed erase, followed by journaled publication. Existing USB contents are not backed up on the phone or retained as on-USB archives. The phone library and staged export are preserved; transaction markers support resuming the new export, not restoring the old library.

USBBackupCleanupTests passes measurement/deletion of complete and partial legacy copies, interrupted cleanup quarantine, preservation of library/audio/metadata/stages, idempotence and symlink protection. USBReplacementStoreTests independently reads the published catalog and verifies no phone recovery directory or on-USB reset archive is created.

Old app-owned USB Recovery Backups are cleaned only through the approved cleanup request or explicit Storage control. Cleanup never visits USB volumes, Audio, library.json, USB Drafts, Transfer Backups or Experimental Exports. The retired full-backup restore UI is removed. Storage shows automatic full backups Off and provides legacy-copy cleanup.

A read-only device inventory measured 3,458,491,452 bytes of legacy full/partial USB backup copies before cleanup. Small library metadata snapshots and current staged export data remain deliberately separate from this cleanup. No physical USB contents are changed by it.

Physical verification completed on CJiPhone: cleanup receipt reports removed=true and 3,458,491,452 bytes removed. Before/after entire library JSON compares equal, retaining all 1,545 tracks and 33 playlists, including metadata and cues. Signed device and simulator builds passed; the updated app is installed and launched. Cleanup did not access or modify a USB volume.

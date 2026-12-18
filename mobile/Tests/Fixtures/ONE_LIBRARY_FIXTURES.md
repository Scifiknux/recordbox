# Synthetic OneLibrary fixtures

The `one-library-*.db` and `-wal` files contain only artificial metadata, no user library or audio. They were generated with an independent SQLCipher implementation using the public OneLibrary compatibility passphrase and SQLCipher 4 defaults. The basic fixture has one track (ID 42), one folder, one playlist with a repeated membership, key 8A, BPM 128.50 and play count 17. The WAL fixture commits an update to play count 23 in the log without checkpointing the copied main file.

The native CommonCrypto decoder, WAL replayer and reader must recover these records. Tampered salt, IV, ciphertext, MAC, partial pages and WAL checksums must fail. The native encoder's output was separately opened with the independent engine and passed SQLite integrity checking. These fixtures establish binary/schema mechanics; they are not evidence of XDJ-AZ hardware export compatibility. No vendor library or desktop app is needed by the mobile runtime.

## Native writer FLAC codec fixtures

`writer-16bit.flac` and `writer-24bit.flac` are original generated 16-second mono 44.1 kHz click/tone signals, encoded as FLAC at their named source bit depths with FFmpeg for development regression tests. They contain no third-party music. FFmpeg is not used by the app. CodecExportTests reads STREAMINFO, exports both files byte-identically, checks OneLibrary bitDepth values and checks unsupported/truncated headers. On this Mac Core Audio reports mBitsPerChannel=0 for both compressed files, reproducing the previous false rejection.

`writer-padded.mp3` is the same original generated 16-second signal encoded with FFmpeg/libmp3lame at 64 kbps for compressed-audio EOF cue regression tests. It contains no third-party music. CueExportTests checks packet-table padding, exports a cue within one analysis frame of the encoded end, and verifies unchanged cue timestamps and audio hashes. An optional command-line argument tests the privately retained user MP3; that song is not bundled.

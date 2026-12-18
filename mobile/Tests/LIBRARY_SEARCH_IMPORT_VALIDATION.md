# Library search, card layout and M4A recovery

Changes: mixed playlist/track Library results; playlist result opens its contents, track result opens its editor; keyboard focus clears on content taps, submit and interactive scroll; playlists and All Tracks show a single custom Library back control with the split-view control removed; collapsed player card is full width and raised eight points above the bottom safe area.

Audio regression: PlaybackImportTests generates WAV, AAC/M4A and ALAC/M4A. Each is decoded through both the ordinary path and AVAssetReader → 24-bit WAV fallback, checks duration and ordinary-file byte-preserving selection, and rejects corrupt input through both paths. Playback/waveform/cache checks remain in the same executable.

Physical checks still needed:

- Search a string matching both a playlist and a track; open each result. Confirm playlist Back returns to Library and only one back control is shown.
- Focus search; tap blank list space, a row and the card; scroll; confirm the keyboard dismisses without blocking row taps or scrolling.
- Play a track on iPhone and iPad, confirm full card width and complete bottom waveform with home indicator visible, then expand/collapse.
- Retry Walk on Dust.m4a. Original file has not yet been supplied, so its precise container/codec/integrity issue is unverified. A fallback cannot repair protected or truncated audio.

The alternate path changes only the app's private copy, retains readable metadata, and may increase storage. No USB format or writer logic changed.

# Unified workspace/editor validation

Implementation: direct Library, Export/Practice mode menu, connection-colored USB button, two-item Plus menu, optional desktop migration within Sync Manager. Playlist buttons have plain full-row hit targets; the collapsed card overlays only its own bounds. Native track hold menus expose playlist/library removal, add to playlist and multi-select. Expanded editor covers Library/search, with no green outline. Combined waveform, cue pads and grid mode; combined metadata/tags via information button; no Media/Analysis sections. Existing local estimates remain automatic when needed.

VinylScratchTests exercises signed PCM interpolation at ±0.5/1/2 speed, pitch/direction, smoothed direction changes, stationary silence, boundary clamping and bounded cache. The AVAudioEngine integration runs forward/reverse scrubbing during play and pause, verifies the original playback state after release, and verifies saved hotcue triggers start from pause and jump while playing.

Physical checklist:

1. Open Library directly, tap playlists without searching, then use the single Back button. Plus offers only New Playlist/Import Music. Practice is a placeholder; Export restores Library. USB icon indicates connection state and opens Sync Manager.
2. Hold a track in a playlist: remove from playlist, remove from library and add to playlist are available. In All Tracks, no playlist-removal action. Audio originals remain retained.
3. Expand the bottom card by tap or drag. Search is covered; no green border. Close/Save returns to Library.
4. Set/jump all eight hotcues while playing and paused. Saved pad tap must jump and play. Hold a pad: Clear popover must anchor to that pad, including on iPhone, and clearing must not trigger audio. Save/reopen verifies persistence.
5. Toggle Edit beatgrid: hotcue pads switch to tapper/grid tools. Information toggles metadata/tags. Small CUE records a memory cue.
6. Scrub in both directions and release with momentum. Listen for pitch-following reverse/forward sound, verify play/pause state, and test rapid cue/beat jumps, pinch while coasting, app backgrounding and cold PCM cache. Physical listening/route latency (especially Bluetooth), long tracks and iPad layouts remain outstanding.

The renderer prepares small PCM buffers on the decoder queue, not the realtime render callback. PCM cache misses can delay buffer preparation; this is a preparation preview engine and is not claimed to match professional DJ hardware latency.

Validation result (2026-12-17): signed iOS and iOS Simulator builds passed; VinylScratchTests passed including live AVAudioEngine scratch-release and paused/playing hotcue assertions. Simulator launch screenshot confirms direct Library with mode/USB and Plus controls. Device installation completed for the workspace/editor milestone; the final per-pad hotcue update is installed in the same session. Native touch/popover placement and physical listening remain on the checklist.

Transport correction: Return to start is retained at the far left. CUE is a separate 36-point circular control with a 44-point touch target, directly left of the 64-point Play/Pause circle. Four-beat jumps remain on the right. This layout-only change leaves playback/cue behavior intact.

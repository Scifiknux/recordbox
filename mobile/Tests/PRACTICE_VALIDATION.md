# Practice validation

> In file paths, `*` matches the existing name prefix. Verify the full path before using a match.

Run from the repository root on a Mac with Xcode.

```sh
work=$(mktemp -d)
clang -Wall -Werror -O2 -fsanitize=address,undefined \
  mobile/Tests/PracticeDSPTests.c mobile/*Mobile/Sources/PracticeDSP.c \
  -o "$work/dsp"
"$work/dsp"
```

The render test uses constant samples and 400, 440 and 1600 Hz tones. It checks
echo decay with a stationary playhead, flat EQ gain, full cut, independent mid bands, quiet signal compression gain, elapsed
sample times on both decks, fader endpoints, independent cue routing, delayed
starts, loop wrapping, reverse position, peak bounds, master capture, generation
changes and pitch retention. It does not measure the musical quality of stretching.

`PracticeSessionTests.run(fixture:)` is an asynchronous main-actor simulator
test. Run it in a test host with the mobile sources, passing a readable URL for
`mobile/Tests/Fixtures/writer-16bit.flac`. It creates a separate library and
practice directory in temporary storage. The simulated channel faders are muted.
It checks dual decoding, grid math, linked starts, trainer results, CAF duration,
explicit cue and set saves, and persistence across practice sessions.

## On-device checks

1. Load two local tracks, one 44.1 kHz and one 48 kHz. Test portrait, rotate,
   return to portrait, and confirm continuous playback and aligned playheads.
2. Start both tracks with the center buttons. Tap and hold the rim without
   moving and verify playback continues. Rotate clockwise and counterclockwise,
   checking that tempo returns on release. Enable Beat Sync on B and bend A. Listen for drift over a full
   track. Test a short loop near an audio page boundary and at both tempo limits.
   Move the master tempo fader and verify both BPM readouts agree. Turn on
   Echo, pause, and check that repeats decay without advancing the playhead.
   Toggle Quantize and compare new hot cue positions on and off the grid.
   Check the missing-buffer counter in Settings before and after long seeks.
3. Mark OUT on A and IN near the start of B. Rehearse twice with repeat enabled.
   Confirm B waits when necessary, the two marks meet, and the fader resets.
4. Set a hot cue and a hot loop. Load another track, then reload the first track on both decks.
   Verify both pads and the loop length. Shift-clear one pad and confirm both decks update.
   Relaunch without saving manually and verify only the remaining pad appears in Practice and Export.
5. Start at low monitor level. With a DJ splitter check left master and right
   pre-fader cue. With a four-output USB device test stereo pairs 1–2 and 3–4.
   Unplug the output and verify playback stops. Test MIDI events on channels 1/2.
6. Record a crossfade with both channels audible. Stop, share the local CAF to
   Files, and listen for clipping, clicks and monitoring bleed. Test interruption
   during recording and check whether the resulting file opens.
7. Try a long track on each deck while browsing a large playlist on iPad.
   Check peak memory, thermal load, touch latency and any audible dropouts.
8. Open different playlists on A and B, sort one by descending BPM and the
   other by key, then scroll several screens. Dismiss and reopen both browsers.
   Check the first visible track, sort and playlist. Repeat with a search term.
9. Play a 7A master. Verify green badges for 6A, 7A, 8A and 7B, and gray
   badges for 8B and 9A. Shift the master key and recheck compatibility.
   Play a track through the master output. Confirm its text turns green
   independently of its key, then start a new set and check the marks clear.
10. In portrait Mixer, drag the two filter dials in opposite directions.
    Tap one dial. Verify it centers and the other deck stays unchanged.
11. On each player and in Mixer, hold Cue, press Play, then release Cue.
    Verify continuous playback. Repeat without Play and verify return and pause.
    Jog a paused deck both ways with Quantize off and place a hot cue.
12. Load a replacement with Beat Sync and Master Tempo on and Quantize off.
    Check settings, BPM and the moving master grid with the other deck paused.
13. Crossfade two loud tracks. Compare the two Audio status counters before
    and after any audible stutter, including with Master Tempo enabled.
14. In portrait, arm Shift. Tap Cue to clear the return point, then rearm
    and tap a lit hot pad. Confirm neither gesture changes the playhead or
    triggers audio. Check that Shift cancels on a deck change.
15. Sync B to A, start B and pause A. Load a different BPM on A. B should
    keep its speed and A should match B. Lock B as Master and pause B while
    A plays. Check that B remains master until unlocked.
16. Load a track with a main cue at zero. Shift + Cue must remove the marker
    without moving playback. Scrub to 0:00.927 with Quantize on and tap SET.
    Verify the exact timestamp after release, explicit cue save and reload.
    Check the same position in Export, then pause and reposition the cue.
17. Load equal-BPM tracks at different positions and sync. Confirm Tempo Reset
    stays lit with a centered slider and 0.00%. Check ±0.01% changes still show.
    With an 8A master and a 9A follower, open Key Shift on the follower. Check
    that 9A is green, shifting up to 4A removes green, and reset restores it.

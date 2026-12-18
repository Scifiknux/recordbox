# Transport haptics

Shared main-actor UIKit generators provide light transport impacts and prepared selection ticks for scrub beat crossings. No haptic calls run on the audio decode/render queue. Button feedback is attached to actual actions; existing hotcue playback does not call toggle, so it produces one action impact. Empty pads and CUE record through the same recording action.

ScrubHapticsTests covers phase-aligned grid boundaries, forward/reverse traversal, variable tempo, BPM fallback, exact-boundary deduplication, resets and invalid timing. Native waveform callbacks emit during direct drag and coasting only. The collapsed/overview waveform receives beat timing while keeping its overview beat lines hidden. Fast multi-beat crossings in one display update coalesce rather than enqueue delayed pulses.

Physical checklist: play/pause from editor/row/card, CUE, start, each four-beat jump, setting/jumping hotcues; drag slowly across known beats in both directions, across a variable-grid segment, then release with momentum; ordinary playback must remain tactically silent. Check that pinch, track changes and view dismissal stop scrub ticks. iPads without haptic hardware may not emit feedback; respect system settings. Simulator tests cannot validate physical haptic strength or feel.

Verification: signed device and simulator builds passed. ScrubHapticsTests passed all boundary/phase/reversal/variable-tempo assertions. Updated build installed on CJiPhone; physical feedback strength and device-level delivery remain a hands-on check.

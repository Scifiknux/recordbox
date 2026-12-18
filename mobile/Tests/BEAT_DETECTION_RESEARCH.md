# Offline tempo and grid research — December 16, 2026

Sources were inspected read-only in separate `/tmp` checkouts. No JavaScript runtime, Node server, browser DSP, FFmpeg, cloud model, or third-party source code was added to the mobile application.

| Project / inspected revision | Useful technique | Mobile decision |
| --- | --- | --- |
| [beat-grid](https://github.com/nguyenthienthanh/beat-grid), `00df15b3e2474bb30233c5e3a0ab5aff1805270e` | Positive log-energy onset changes, autocorrelation, expected-tempo prior and phase chosen across repeated onsets | Independently implement compressed multiband onset energy and global steady-tempo/phase fitting in Swift. MIT source; no copied implementation. |
| [Master Beater](https://github.com/DeeKozman/master-beater), `de83a582baf2ac11c66d99e4cc7c07a4ce7fd0d8` | 40–150 Hz bass filtering, peak interval histogram, visible editable beat sequence and explicit beat-one control | Useful kick emphasis and editor reference. No license granting code reuse was found in the checkout; no source copied. Its Node/FFmpeg rendering and stretching are outside the mobile scope. |
| [audiojs/beat](https://github.com/audiojs/beat), `ba1a223805421e248a7a7ea87b41d9dfde1ba08a` | Spectral/energy/multiband onset alternatives, autocorrelation/comb tempo estimation, phase fitting and dynamic-programming beat tracking | Use independent multiband onset and comb phase-coherence concepts. Keep a steady grid by default; unrestricted DP tempo variation would conflict with the requested steady-tempo policy. MIT source; no copied implementation. |

## Native version 3

Three inexpensive first-order frequency bands distinguish bass, mids and high-frequency attacks. Every 256 decimated samples, positive differences in log-compressed band RMS produce an onset envelope. Bass receives modest extra weight. Autocorrelation ranks tempo candidates using support at one, two and four periods; a broad log-tempo prior reduces some aliases. Default search is approximately 70–190 BPM, centered on 100 BPM. An available source/manual BPM can supply the prior and extend the slow end of the range. This prior is a heuristic, not confidence or genre recognition.

A phase histogram scores repeated onset alignment while refining the candidate tempo in 0.02 BPM steps within ±2 BPM. The fitted phase initializes automatic grid suggestions, replacing the previous single loudest early transient. Manual bar-one identity remains necessary; an attack or phase peak is not proof of a downbeat. Timing estimates are bounded and local, with cancellation checks. Key analysis is unchanged.

The prior and harmonic scoring were adjusted during comparison with the three available AZ tracks; these tracks are development/tuning examples, **not an independent accuracy-validation corpus**:

| Read-only source | AZ BPM | Native preliminary estimate |
| --- | ---: | ---: |
| WAV reference | 83.99 | 84.00 |
| M4A reference | 85.50 | 85.50 |
| MP3 reference | 122.00 | 122.00 |

The initial version-3 candidate ranking gave approximately 112/114/163 BPM on these same files. Multi-period support and octave ranking removed those subdivision errors in this sample. Regression checks include synthetic 84/85.5/96/120/122/128 BPM, silence, tonal input, tempo changes and cancellation. None establishes commercial-analysis equivalence. Slow/fast music outside the default range, swing, syncopation, weak percussion and half/double ambiguity remain limitations. Grid phase/bar-one accuracy has not been established against the AZ examples. Hardware analysis takes priority when available.

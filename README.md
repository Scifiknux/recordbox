# PrepDecks

Prepare playlists, edit cues, rehearse transitions on two decks and sync a USB drive. Start with the [iPhone and iPad guide](mobile/README.md).

## Desktop application

An unofficial, open-source macOS app for getting ready for a DJ set: organise your music library, analyse tracks, set cues and build playlists, then export them to a USB drive for Pioneer CDJ/XDJ players.

> **Not affiliated with AlphaTheta or Pioneer DJ.** rekordbox is a trademark of AlphaTheta Corporation. This is an independent project that uses rekordbox's preparation workflow as the reference for how things should behave.

## Privacy and safety

- Runs entirely on your Mac. No account, no cloud.
- Design rule: it never modifies your existing rekordbox library or your original audio files.

## Run the macOS application

With Rust and Cargo installed, run these commands from the repository root.

```bash
cd app
cargo run --release
```

See [USB format notes](app/MECHANICS.md) for the desktop writer and [third-party notices](app/THIRD-PARTY-NOTICES.md) for dependency licenses.

## Licence

MIT. See [LICENSE](LICENSE).

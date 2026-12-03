# Suno to Ableton (sunoLive)

A macOS app that turns a Suno export into a ready-to-open Ableton Live project. You give it the stems, the full mixdown and the MIDI parts; it builds `<Song> Project/<Song>.als` with everything lined up at bar 1, at the song's tempo.

## Layout

| Path | What it is |
| --- | --- |
| `SunoLive.xcodeproj` | The SwiftUI app. Open this in Xcode. |
| `SunoLive/` | UI: drop zone, settings, template options, sound picker, build log. |
| `SunoLiveKit/` | Swift package with all the logic. Tested with `swift test`. |

### SunoLiveKit

- `SunoImporter`: unzips the dropped files and finds audio and MIDI.
  - Stem names come from Suno's `Song (Stem)` pattern or its numbered stem download (`0 Lead Vocals.mp3`). The mixdown is the file named after the song.
  - Each Suno MIDI file (`Song (Bass).mid`) is one stem. Suno splits it into fragment tracks labelled with arbitrary GM instruments; these are merged into one part. Drum-channel hits in a pitched stem (or pitched notes in a drum stem) become a second part, such as "Bass (drum hits)".
  - Suno's MIDI has a tempo map that follows the performance (for example 135.8–139.6 BPM). By default the project follows it (see "How a build works").
- `MIDIFile`: reads Standard MIDI Files (format 0 and 1), converts note times to beats and builds a `TempoMap`.
- `LiveSet` / `LiveSetBuilder`: reads and writes `.als` files, which are gzip-compressed XML.
  - New tracks are copies of tracks already in a base set, emptied and then filled. This keeps every element Live expects.
  - The builder gives the copies fresh internal IDs and sets the tempo and time signature.
  - It adds groups, routes tracks into them, and writes audio clips (warped at the song tempo) and MIDI clips.
- `LiveTemplate`: reads one of your own sets. It splits each track's devices into the sound (MIDI effects plus the instrument) and the effects after it, then matches tracks to Suno parts by name and instrument type.
- `AbletonInstall`: finds installed copies of Live. Each has an empty `DefaultLiveSet.als` to start from and a Core Library of instrument presets, used as default sounds. Live 12 keeps these under `Core Library/Racks`; Live 13 moved them to `Core Library/Presets` (with retired folders such as Winds under `Presets/Legacy`). Both layouts are searched.
- `ProjectLocation`: the default save folder (`~/Music/Ableton`) and a check for folders macOS protects (see "Known gaps").
- `ProjectBuilder`: runs the whole build. It creates the project folder, copies samples into `Samples/Imported`, picks a sound for each MIDI part, and writes the `.als`.

## How a build works

1. **Choose the base set.** This is your template `.als` if you chose one; otherwise it's Live's built-in empty set.
2. **Lay out the tracks.**
   - An **Audio** group: the mixdown first (muted by default), then each stem.
   - A **MIDI** group: one track per part, each with a sound from one of these sources:
     - the best-matching track in your template
     - a Core Library preset for the part's category
     - whatever you chose in "Pick sounds per track…"
3. **Set the timing.**
   - **Follow Suno's tempo map** (on by default when the MIDI has one): the map becomes stepped tempo automation on the main track, so Live's grid follows the song. Each audio clip gets a warp marker at every tempo change, so it still plays at its original speed. The MIDI keeps Suno's beat positions.
   - **Constant tempo**: with the option off, or when there's no tempo map, the project runs at the BPM field. Notes are re-timed through real time so they stay with the audio, but they drift off the grid.
   - **Snap MIDI** (on by default): notes within 1/64 of a 1/16 line move onto it; notes further away (triplets, swing, pushes) keep their timing. On "Rising Light" this puts 91% of notes exactly on the grid.
4. **Apply template options.** If a template is loaded, the checkboxes control what carries over: instruments, effects, return tracks with their sends, the master chain, and fader/pan levels.

## Develop

```bash
open SunoLive.xcodeproj
```

```bash
cd SunoLiveKit && swift test
```

To test against one of your own sets:

```bash
cd SunoLiveKit && SUNOLIVE_TEMPLATE="/path/to/Set.als" swift test --filter testBuildsWithUserTemplate
```

To import and build a real Suno export (paths separated by `:`; the project goes to `SUNOLIVE_OUTPUT` or a temp folder):

```bash
cd SunoLiveKit && SUNOLIVE_INPUTS="/path/Song.wav:/path/Song Audio Stems:/path/Song MIDI" swift test --filter testBuildsRealExport
```

The end-to-end tests need Ableton Live installed in `/Applications` and are skipped without it.

## Releasing

`scripts/release.sh` builds a universal `Suno to Live.app` and signs it with your Developer ID. It then notarizes it with Apple, staples the ticket, checks it the way Gatekeeper checks a download, and zips it to `build/release/SunoLive-<version>-macOS.zip`.

Before the first release, check the keychain has a "Developer ID Application" certificate. Then save notary credentials, using an [app-specific password](https://account.apple.com):

```bash
xcrun notarytool store-credentials "sunolive-notary" --apple-id "you@example.com" --team-id YOURTEAMID
```

Then, with your changes committed:

```bash
scripts/release.sh 0.2.0 --publish
```

Leave off `--publish` to build the zip without uploading. With `--publish`, the script creates GitHub release `v0.2.0` at the current commit, with notes from `RELEASE_NOTES=<file>` or generated by GitHub. If that release already exists, its zip is replaced. `SIGN_IDENTITY`, `NOTARY_PROFILE` and `GH_REPO` override the defaults.

## Known gaps / next steps

- **Checked in Live 12.1 and 13 beta (built from Live's default set):** a generated set opens and its audio clips play.
- **What Live needs for clips to load.** Each project gets an empty `Ableton Project Info` folder: clips point at their samples relative to the project, and Live only treats a folder with that marker as a project. Without it, Live 13 shows every clip as "Sample Offline" and its `Log.txt` says "The file … could not be opened". Each clip also stores the sample's `OriginalCrc` (CRC-16/BUYPASS of its first 16 KiB); Live treats a file whose checksum doesn't match as a different file. Live reads its log from `~/Library/Preferences/Ableton/Live <version>/Log.txt`. Reopening a set Live already has open doesn't reload it, so test with a fresh copy.
- **Rack presets are converted, not copied.** A Core Library `.adg` keeps its chains outside the rack device, as `…BranchPreset`s holding presets for their devices and mixer. They're rebuilt as the `…Branch` elements a set stores, with distinct list ids, or the track gets an empty rack that makes no sound. Live refuses a set with repeated ids in any list ("Non-unique list ids"). The set is saved in the presets' format, from Live's 8-track template when `DefaultLiveSet.als` is older.
- **Re-downloaded files keep working.** Browser copy suffixes such as `Song (1).wav` or `Song MIDI (1)-1` are ignored when naming tracks and finding the mixdown.
- **Tested against one real Suno download** ("Rising Light": WAV mixdown, numbered MP3 stems, per-stem MIDI). Other exports may name things differently. Try one with `SUNOLIVE_INPUTS` (see Develop).
- **Template effects reach MIDI tracks only.** Audio stems don't get effects from template audio tracks yet.
- **Tempo-map sets carry hundreds of tempo steps.** Following Suno's map means one automation step per tempo change (507 on "Rising Light"), and 1/16 snapping can't place notes Suno transcribed loosely, such as FX.
- **Version mixing.** Group tracks and Core Library presets come from the installed Live (12). If your template was saved in a newer Live (13), those pieces are older-format XML inside a newer set. Live normally upgrades this, but check it.

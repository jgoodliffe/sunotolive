# Suno to Ableton (sunoLive)

A macOS app that turns a Suno export into a ready-to-open Ableton Live project. You give it the stems, the full mixdown and the MIDI parts; it builds `<Song> Project/<Song>.als` with everything lined up at bar 1, at the song's tempo.

## Layout

| Path | What it is |
| --- | --- |
| `SunoLive.xcodeproj` | The SwiftUI app. Open this in Xcode. |
| `SunoLive/` | UI: drop zone, settings, template options, sound picker, build log. |
| `SunoLiveKit/` | Swift package with all the logic. Tested with `swift test`. |

### SunoLiveKit

- `SunoImporter`: unzips the dropped files and finds audio and MIDI. It names stems from Suno's `Song (Stem).wav` pattern, finds the mixdown, splits multi-track MIDI into separate parts, and reads the BPM from the MIDI tempo.
- `MIDIFile`: reads Standard MIDI Files (format 0 and 1) and converts note times to beats.
- `LiveSet` / `LiveSetBuilder`: reads and writes `.als` files, which are gzip-compressed XML.
  - New tracks are copies of tracks already in a base set, emptied and then filled. This keeps every element Live expects.
  - The builder gives the copies fresh internal IDs and sets the tempo and time signature.
  - It adds groups, routes tracks into them, and writes audio clips (warped at the song tempo) and MIDI clips.
- `LiveTemplate`: reads one of your own sets. It splits each track's devices into the sound (MIDI effects plus the instrument) and the effects after it, then matches tracks to Suno parts by name and instrument type.
- `AbletonInstall`: finds installed copies of Live. Each has an empty `DefaultLiveSet.als` to start from and a Core Library of instrument presets, used as default sounds.
- `ProjectBuilder`: runs the whole build. It creates the project folder, copies samples into `Samples/Imported`, picks a sound for each MIDI part, and writes the `.als`.

## How a build works

1. **Choose the base set.** This is your template `.als` if you chose one; otherwise it's Live's built-in empty set.
2. **Lay out the tracks.**
   - An **Audio** group: the mixdown first (muted by default), then each stem.
   - A **MIDI** group: one track per part, each with a sound from one of these sources:
     - the best-matching track in your template
     - a Core Library preset for the part's category
     - whatever you chose in "Pick sounds per track…"
3. **Apply template options.** If a template is loaded, the checkboxes control what carries over: instruments, effects, return tracks with their sends, the master chain, and fader/pan levels.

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

The end-to-end tests need Ableton Live installed in `/Applications` and are skipped without it.

## Known gaps / next steps

- **Checked in Live 12.1 (built from Live's default set):** a generated set opens and its audio clips play. Live's `Log.txt` can still log "The file … could not be opened" for each sample; that happens with ordinary sets too and doesn't mean the clips are offline.

- **Not yet tested against a real Suno download.** File-name and MIDI-layout rules are based on the demo video and common Suno naming. Check them with your own export.
- **Template effects reach MIDI tracks only.** Audio stems don't get effects from template audio tracks yet.
- **Tempo changes are ignored.** Only the first MIDI tempo is used; a warning appears in the log.
- **Version mixing.** Group tracks and Core Library presets come from the installed Live (12). If your template was saved in a newer Live (13), those pieces are older-format XML inside a newer set. Live normally upgrades this, but check it.

import XCTest
@testable import SunoLiveKit

final class GzipTests: XCTestCase {
    func testRoundTrip() throws {
        let original = Data((0..<50_000).map { UInt8(truncatingIfNeeded: $0 * 31 % 251) })
        let compressed = try Gzip.compress(original)
        XCTAssertTrue(Gzip.isGzipped(compressed))
        XCTAssertEqual(try Gzip.decompress(compressed), original)
    }

    func testMatchesSystemGunzip() throws {
        let dir = try TestFiles.temporaryDirectory()
        let file = dir.appendingPathComponent("test.gz")
        try Gzip.compress(Data("<Ableton>hello</Ableton>".utf8)).write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        process.arguments = ["-t", file.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "gunzip should accept our output")
    }
}

final class MIDIFileTests: XCTestCase {
    func testParsesTempoNamesProgramAndNotes() throws {
        var smf = SMFWriter()
        smf.addTrack(SMFWriter.tempo(104) + SMFWriter.meta(0x58, [3, 2, 24, 8]))
        smf.addTrack(SMFWriter.name("Lead Vocal") + SMFWriter.notes([(0, 480, 60, 100), (240, 720, 64, 90)], program: 52))

        let midi = try MIDIFile(data: smf.data())
        XCTAssertEqual(midi.initialBPM ?? 0, 104, accuracy: 0.01)
        XCTAssertEqual(midi.timeSignature, TimeSignature(3, 4))
        let track = try XCTUnwrap(midi.tracks.last)
        XCTAssertEqual(track.name, "Lead Vocal")
        XCTAssertEqual(track.program, 52)
        XCTAssertEqual(track.notes.count, 2)
        XCTAssertEqual(track.notes[0], MIDINote(key: 60, velocity: 100, startBeat: 0, durationBeats: 1))
        XCTAssertEqual(track.notes[1].startBeat, 0.5)
        XCTAssertEqual(track.notes[1].durationBeats, 1.5)
    }

    func testRunningStatusAndNoteOffEvents() throws {
        // note on C4, running-status note on E4, explicit note-offs
        let body: [UInt8] = [0x00, 0x90, 60, 100, 0x00, 64, 100, 0x83, 0x60, 0x80, 60, 0, 0x00, 0x80, 64, 0]
        var smf = SMFWriter()
        smf.addTrack(body)
        let notes = try MIDIFile(data: smf.data()).tracks[0].notes
        XCTAssertEqual(notes.map(\.key), [60, 64])
        XCTAssertEqual(notes.map(\.durationBeats), [1, 1])
    }

    func testRejectsNonMIDI() {
        XCTAssertThrowsError(try MIDIFile(data: Data("RIFF....WAVE".utf8)))
    }

    func testDrumChannelDetection() throws {
        var smf = SMFWriter()
        smf.addTrack(SMFWriter.notes([(0, 100, 36, 100)], channel: 9))
        XCTAssertTrue(try MIDIFile(data: smf.data()).tracks[0].usesDrumChannel)
    }
}

final class NamingTests: XCTestCase {
    func testPartNames() {
        XCTAssertEqual(SunoImporter.partName(fromFilename: "Empty Arcade (Vocals)", songName: "Empty Arcade").name, "Vocals")
        XCTAssertEqual(SunoImporter.partName(fromFilename: "1_01 - Zedd - 365_(Vocals)", songName: nil).name, "Vocals")
        XCTAssertEqual(SunoImporter.partName(fromFilename: "Empty Arcade - Backing_Vocal", songName: "Empty Arcade").name, "Backing Vocal")
        let mix = SunoImporter.partName(fromFilename: "Empty Arcade", songName: "Empty Arcade")
        XCTAssertFalse(mix.tagged)
    }

    func testDuplicateDownloadSuffixes() {
        XCTAssertEqual(SunoImporter.withoutCopySuffix("Mk27Apr-e1-tiny (1)"), "Mk27Apr-e1-tiny")
        XCTAssertEqual(SunoImporter.withoutCopySuffix("Song MIDI (1)-1"), "Song MIDI")
        XCTAssertEqual(SunoImporter.withoutCopySuffix("Song (Bass) (2)"), "Song (Bass)")
        XCTAssertEqual(SunoImporter.withoutCopySuffix("Song copy 2"), "Song")
        XCTAssertEqual(SunoImporter.withoutCopySuffix("Song (Bass)"), "Song (Bass)")
        XCTAssertEqual(SunoImporter.withoutCopySuffix("365"), "365")

        // A re-downloaded mixdown is still the mixdown, not a stem called "1".
        let mix = SunoImporter.partName(fromFilename: "Night Drive (1)", songName: "Night Drive")
        XCTAssertFalse(mix.tagged)
        XCTAssertEqual(SunoImporter.partName(fromFilename: "Night Drive (Bass) (1)", songName: "Night Drive").name, "Bass")
    }

    func testSongNameGuess() {
        let downloads = ["Mk27Apr-e1-tiny (1).wav", "Mk27Apr-e1-tiny Stems (132BPM)", "Mk27Apr-e1-tiny MIDI (1)-1"]
            .map { URL(fileURLWithPath: "/tmp/\($0)") }
        XCTAssertEqual(SunoImporter.guessSongName(inputs: downloads), "Mk27Apr-e1-tiny")
        XCTAssertEqual(SunoImporter.guessSongName(inputs: [URL(fileURLWithPath: "/tmp/Mk27Apr - Extended. Stems (132BPM).zip")]), "Mk27Apr - Extended")

        let urls = ["Empty Arcade.zip", "Empty Arcade MIDI.zip"].map { URL(fileURLWithPath: "/tmp/\($0)") }
        XCTAssertEqual(SunoImporter.guessSongName(inputs: urls), "Empty Arcade")
        let loose = ["Night Drive (Vocals).wav", "Night Drive (Bass).wav"].map { URL(fileURLWithPath: "/tmp/\($0)") }
        XCTAssertEqual(SunoImporter.guessSongName(inputs: loose), "Night Drive")
    }

    func testClassification() {
        XCTAssertEqual(InstrumentCategory.classify("Lead Vocal"), .vocals)
        XCTAssertEqual(InstrumentCategory.classify("Backing_Vocal"), .backingVocals)
        XCTAssertEqual(InstrumentCategory.classify("Synth Bass"), .bass)
        XCTAssertEqual(InstrumentCategory.classify("Synth Pad (Lead 2 (sawtooth))"), .pad)
        XCTAssertEqual(InstrumentCategory.classify("String Section"), .strings)
        XCTAssertEqual(InstrumentCategory.classify("Woodwinds"), .woodwinds)
        XCTAssertEqual(InstrumentCategory.classify("Drum Kit"), .drums)
        XCTAssertEqual(InstrumentCategory.classify("FX"), .fx)
        XCTAssertEqual(InstrumentCategory.classify("Part 3", gmProgram: 33), .bass)
        XCTAssertEqual(TimeSignature.fourFour.abletonEnumValue, 201)
    }
}

final class SunoLayoutTests: XCTestCase {
    func testNumberedStemNames() {
        XCTAssertEqual(SunoImporter.partName(fromFilename: "0 Lead Vocals", songName: "Rising Light").name, "Lead Vocals")
        XCTAssertTrue(SunoImporter.partName(fromFilename: "3 Bass", songName: nil).tagged)
        XCTAssertEqual(SunoImporter.partName(fromFilename: "808 Bass", songName: nil).name, "808 Bass")
    }

    func testTempoMapTiming() {
        // 2 beats at 120 (1 s), then 60 BPM: beat 3 is at 2 s.
        let map = TempoMap([MIDITempoEvent(beat: 0, bpm: 120), MIDITempoEvent(beat: 2, bpm: 60)])
        XCTAssertEqual(map.seconds(atBeat: 1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(map.seconds(atBeat: 3), 2, accuracy: 1e-9)
        XCTAssertEqual(map.averageBPM(over: 3), 90, accuracy: 1e-9)
        XCTAssertEqual(SunoImporter.roundedBPM(136.97), 137)
        XCTAssertEqual(SunoImporter.roundedBPM(136.81234), 136.81)
    }

    func testNotesFollowRealTimeAtProjectTempo() {
        let map = TempoMap([MIDITempoEvent(beat: 0, bpm: 120), MIDITempoEvent(beat: 2, bpm: 60)])
        let part = MIDIPart(id: UUID(), sourceURL: URL(fileURLWithPath: "/x.mid"), name: "x",
                            notes: [MIDINote(key: 60, velocity: 100, startBeat: 3, durationBeats: 1)],
                            program: nil, isDrums: false, category: .synth, tempoMap: map)
        // Beat 3 is 2 s in; at 90 BPM that is beat 3, and its 1 s length is 1.5 beats.
        let note = part.notes(atBPM: 90)[0]
        XCTAssertEqual(note.startBeat, 3, accuracy: 1e-9)
        XCTAssertEqual(note.durationBeats, 1.5, accuracy: 1e-9)
    }

    /// Mirrors Suno's layout: `Song (Bass).mid` holds a name-only track 0, then fragments with arbitrary
    /// GM names, including drum-channel hits, and a drifting tempo map.
    func testSunoStemFileBecomesOnePartPlusDrumHits() throws {
        let dir = try TestFiles.temporaryDirectory()
        var smf = SMFWriter()
        smf.addTrack(SMFWriter.name("Rising Light (Bass)") + SMFWriter.tempo(136) + SMFWriter.meta(0x51, [0x06, 0xBB, 0x0C], delta: 960))
        smf.addTrack(SMFWriter.name("Electric Bass (finger)") + SMFWriter.notes([(0, 480, 40, 100), (240, 480, 40, 90)], program: 33))
        smf.addTrack(SMFWriter.name("Lead 2 (sawtooth)") + SMFWriter.notes([(960, 480, 43, 100)], channel: 1, program: 81))
        smf.addTrack(SMFWriter.name("drums") + SMFWriter.notes([(0, 60, 42, 100)], channel: 9, program: 0))
        try smf.data().write(to: dir.appendingPathComponent("Rising Light (Bass).mid"))

        let suno = try SunoImporter.load([dir.appendingPathComponent("Rising Light (Bass).mid")], workDirectory: dir.appendingPathComponent("work"))
        XCTAssertEqual(suno.midiParts.map(\.name).sorted(), ["Bass", "Bass (drum hits)"])
        let bass = try XCTUnwrap(suno.midiParts.first { $0.name == "Bass" })
        XCTAssertEqual(bass.category, .bass)
        XCTAssertFalse(bass.isDrums)
        // The two overlapping E2s are cut so they don't overlap.
        XCTAssertEqual(bass.notes.map(\.startBeat), [0, 0.5, 2])
        XCTAssertEqual(bass.notes[0].durationBeats, 0.5)
        XCTAssertTrue(try XCTUnwrap(suno.midiParts.first { $0.name == "Bass (drum hits)" }).isDrums)
        XCTAssertEqual(suno.bpmSource, "MIDI tempo map (average)")
    }
}

final class GridTests: XCTestCase {
    func testBeatAtSecondsInvertsSeconds() {
        let map = TempoMap([MIDITempoEvent(beat: 0, bpm: 120), MIDITempoEvent(beat: 2, bpm: 60), MIDITempoEvent(beat: 3, bpm: 90)])
        for beat in [0, 0.5, 2, 2.5, 3, 7.25] {
            XCTAssertEqual(map.beat(atSeconds: map.seconds(atBeat: beat)), beat, accuracy: 1e-9)
        }
        XCTAssertEqual(map.changes.count, 3)
        XCTAssertEqual(TempoMap([MIDITempoEvent(beat: 0, bpm: 100), MIDITempoEvent(beat: 4, bpm: 100)]).changes.count, 1)
    }

    func testSnapMovesOnlyNearbyNotes() {
        let notes = [
            MIDINote(key: 60, velocity: 100, startBeat: 7.977, durationBeats: 0.48),  // near 8 → snaps, ends near 8.5
            MIDINote(key: 62, velocity: 100, startBeat: 1.333, durationBeats: 0.333), // triplet → stays
            MIDINote(key: 64, velocity: 100, startBeat: 3.01, durationBeats: 0.05),   // short: keeps its length
        ]
        let (snapped, onGrid) = MIDIQuantizer.snap(notes)
        XCTAssertEqual(onGrid, 2)
        let byKey = Dictionary(uniqueKeysWithValues: snapped.map { ($0.key, $0) })
        XCTAssertEqual(byKey[60]?.startBeat, 8)
        XCTAssertEqual(byKey[60]!.durationBeats, 0.5, accuracy: 1e-9)
        XCTAssertEqual(byKey[62]?.startBeat, 1.333)
        XCTAssertEqual(byKey[64]?.startBeat, 3)
        XCTAssertEqual(byKey[64]!.durationBeats, 0.0625, accuracy: 1e-9)
    }
}

final class SampleCRCTests: XCTestCase {
    func testMatchesCRC16Buypass() {
        XCTAssertEqual(SampleCRC.crc(Array("123456789".utf8)), 0xFEE8) // the catalogue check value
        XCTAssertEqual(SampleCRC.crc([UInt8]()), 0)
    }

    func testReadsOnlyTheFirst16KiB() throws {
        let dir = try TestFiles.temporaryDirectory()
        let head = (0..<SampleCRC.prefixLength).map { UInt8(truncatingIfNeeded: $0 * 7) }
        let short = dir.appendingPathComponent("short.wav")
        let long = dir.appendingPathComponent("long.wav")
        try Data(head).write(to: short)
        try Data(head + Array(repeating: 0xAB, count: 5000)).write(to: long)
        XCTAssertEqual(SampleCRC.crc(ofFileAt: short), SampleCRC.crc(head))
        XCTAssertEqual(SampleCRC.crc(ofFileAt: long), SampleCRC.crc(head))
        XCTAssertNil(SampleCRC.crc(ofFileAt: dir.appendingPathComponent("missing.wav")))
    }
}

final class LiveFileFormatTests: XCTestCase {
    func testGroupFreezeSlotsDependOnFormat() {
        XCTAssertEqual(LiveFileFormat.build(of: "12.0_12117"), 12117)
        XCTAssertFalse(LiveFileFormat.groupTracksHaveFreezeSlots("12.0_12117"))
        XCTAssertFalse(LiveFileFormat.groupTracksHaveFreezeSlots("11.0_11300"))
        XCTAssertTrue(LiveFileFormat.groupTracksHaveFreezeSlots("12.0_12402"))
        XCTAssertTrue(LiveFileFormat.groupTracksHaveFreezeSlots("13.0_13013"))
        XCTAssertTrue(LiveFileFormat.groupTracksHaveFreezeSlots(nil))
        XCTAssertTrue(LiveFileFormat.groupTracksHaveFreezeSlots("garbage"))
    }
}

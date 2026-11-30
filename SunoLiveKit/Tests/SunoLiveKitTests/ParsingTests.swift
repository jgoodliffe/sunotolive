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

    func testSongNameGuess() {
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

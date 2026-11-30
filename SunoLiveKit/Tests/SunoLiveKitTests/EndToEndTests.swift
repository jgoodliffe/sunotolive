import XCTest
@testable import SunoLiveKit

/// Builds a full project from a fake Suno export. Needs Ableton Live installed (for its empty default set);
/// skipped otherwise.
final class EndToEndTests: XCTestCase {
    private var ableton: AbletonInstall!
    private var root: URL!

    override func setUpWithError() throws {
        guard let install = AbletonInstall.installed().first else {
            throw XCTSkip("Ableton Live is not installed")
        }
        ableton = install
        root = try TestFiles.temporaryDirectory()
    }

    func testImportFindsStemsMixdownAndMIDI() throws {
        let inputs = try TestFiles.makeSunoExport(in: root)
        let suno = try SunoImporter.load(inputs, workDirectory: root.appendingPathComponent("work"))

        XCTAssertEqual(suno.songName, "Empty Arcade")
        XCTAssertEqual(suno.detectedBPM, 104)
        XCTAssertEqual(suno.stems.count, 3)
        XCTAssertEqual(suno.mixdown?.name, "Empty Arcade")
        XCTAssertTrue(suno.stems[0].isMixdown, "mixdown sorts first")
        XCTAssertEqual(Set(suno.midiParts.map(\.name)), [
            "Lead Vocal", "Drum Kit", "Synth Pad (Lead 2 (sawtooth))", "Synth Pad (Synth Strings 1)",
        ])
        XCTAssertTrue(try XCTUnwrap(suno.midiParts.first { $0.name == "Drum Kit" }).isDrums)
    }

    func testBuildsAValidLiveSet() throws {
        let inputs = try TestFiles.makeSunoExport(in: root)
        let suno = try SunoImporter.load(inputs, workDirectory: root.appendingPathComponent("work"))
        var options = BuildOptions(songName: "Empty Arcade", bpm: 104, saveFolder: root)
        options.ableton = ableton

        var log: [String] = []
        let result = try ProjectBuilder.build(suno, options: options) { log.append($0) }
        print(log.joined(separator: "\n"))
        print("Built:", result.setURL.path)

        let set = try LiveSet(url: result.setURL)
        try assertStructurallyValid(set)

        let names = set.regularTracks.map(LiveSet.trackName)
        XCTAssertEqual(names.first, "Audio")
        XCTAssertTrue(names.contains("MIDI"))
        XCTAssertEqual(set.regularTracks.filter { $0.name == "AudioTrack" }.count, 3)
        XCTAssertEqual(set.regularTracks.filter { $0.name == "MidiTrack" }.count, 4)
        XCTAssertEqual(set.regularTracks.filter { $0.name == "GroupTrack" }.count, 2)

        XCTAssertEqual(set.mainTrack?.at("DeviceChain/Mixer/Tempo/Manual")?.liveValue, "104")

        // Audio clip points at the copied sample and has the right length (4 s at 104 BPM ≈ 6.93 beats).
        let vocals = try XCTUnwrap(set.regularTracks.first { LiveSet.trackName($0) == "Vocals" })
        let clip = try XCTUnwrap(vocals.descendants(named: "AudioClip").first)
        let path = try XCTUnwrap(clip.at("SampleRef/FileRef/Path")?.liveValue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(path.hasPrefix(result.projectFolder.path))
        XCTAssertEqual(Double(clip.at("CurrentEnd")?.liveValue ?? "") ?? 0, 4 * 104 / 60, accuracy: 0.001)

        // Mixdown is muted, stems route into the Audio group.
        let mixdown = try XCTUnwrap(set.regularTracks.first { LiveSet.trackName($0) == "Empty Arcade" })
        XCTAssertEqual(mixdown.at("DeviceChain/Mixer/Speaker/Manual")?.liveValue, "false")
        XCTAssertEqual(vocals.at("DeviceChain/AudioOutputRouting/Target")?.liveValue, "AudioOut/GroupTrack")

        // MIDI notes survive, and a Core Library instrument was loaded.
        let lead = try XCTUnwrap(set.regularTracks.first { LiveSet.trackName($0) == "Lead Vocal" })
        XCTAssertEqual(lead.descendants(named: "MidiNoteEvent").count, 3)
        XCTAssertFalse(LiveDevices.devices(on: lead).isEmpty, "expected a Core Library preset on Lead Vocal")
    }

    /// Optional: run with SUNOLIVE_TEMPLATE=/path/to/Your Set.als to try a real template.
    func testBuildsWithUserTemplate() throws {
        guard let path = ProcessInfo.processInfo.environment["SUNOLIVE_TEMPLATE"] else {
            throw XCTSkip("Set SUNOLIVE_TEMPLATE to test against one of your own sets")
        }
        let template = try LiveTemplate(url: URL(fileURLWithPath: path))
        print(template.summary)
        let inputs = try TestFiles.makeSunoExport(in: root)
        let suno = try SunoImporter.load(inputs, workDirectory: root.appendingPathComponent("work"))
        var options = BuildOptions(songName: "Template Test", bpm: 104, saveFolder: root)
        options.ableton = ableton
        options.template = template

        var log: [String] = []
        let result = try ProjectBuilder.build(suno, options: options) { log.append($0) }
        print(log.joined(separator: "\n"))
        print("Built:", result.setURL.path)
        try assertStructurallyValid(LiveSet(url: result.setURL))
    }

    // MARK: - Invariants Live relies on

    private func assertStructurallyValid(_ set: LiveSet, file: StaticString = #filePath, line: UInt = #line) throws {
        // 1. Pointee ids are unique and below NextPointeeId.
        var seen: [Int: String] = [:]
        var duplicates: [String] = []
        set.liveSet.forEachDescendant { element in
            guard LiveSet.isPointee(element), let id = element.intAttribute("Id") else { return }
            if let other = seen[id] { duplicates.append("\(id): \(other) & \(element.name ?? "")") }
            seen[id] = element.name ?? ""
        }
        XCTAssertTrue(duplicates.isEmpty, "duplicate pointee ids: \(duplicates.prefix(5))", file: file, line: line)
        let next = Int(set.liveSet.firstChild("NextPointeeId")?.liveValue ?? "") ?? 0
        XCTAssertGreaterThan(next, seen.keys.max() ?? 0, "NextPointeeId must exceed every id", file: file, line: line)

        // 2. Track ids are unique, and group references point at real group tracks.
        let ids = set.tracks.compactMap { $0.intAttribute("Id") }
        XCTAssertEqual(ids.count, Set(ids).count, "duplicate track ids", file: file, line: line)
        let groupIds = Set(set.tracks.filter { $0.name == "GroupTrack" }.compactMap { $0.intAttribute("Id") })
        for track in set.regularTracks {
            let parent = Int(track.firstChild("TrackGroupId")?.liveValue ?? "-1") ?? -1
            XCTAssertTrue(parent == -1 || groupIds.contains(parent), "bad TrackGroupId \(parent)", file: file, line: line)
        }

        // 3. Every track has one send per return track.
        let returns = set.returnTracks.count
        for track in set.regularTracks {
            let sends = track.at("DeviceChain/Mixer/Sends")?.childElements("TrackSendHolder").count ?? 0
            XCTAssertEqual(sends, returns, "\(LiveSet.trackName(track)) sends", file: file, line: line)
        }

        // 4. Regular tracks come before return tracks.
        let kinds = set.tracks.map { $0.name ?? "" }
        if let firstReturn = kinds.firstIndex(of: "ReturnTrack") {
            XCTAssertFalse(kinds[firstReturn...].contains { $0 != "ReturnTrack" }, file: file, line: line)
        }
    }
}

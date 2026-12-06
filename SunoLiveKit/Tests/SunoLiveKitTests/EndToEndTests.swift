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

    func testEveryInstallBuildsInItsPresetFormat() throws {
        for install in AbletonInstall.installed() {
            let format = try XCTUnwrap(install.presetFormat, install.displayName)
            let sets = install.buildSets()
            XCTAssertEqual(LiveFileFormat.minorVersion(of: sets.base), format, install.displayName)
            let kinds = try ([sets.base] + sets.prototypes).flatMap { try LiveSet(url: $0).tracks.compactMap(\.name) }
            for kind in ["AudioTrack", "MidiTrack", "GroupTrack"] {
                XCTAssertTrue(kinds.contains(kind), "\(install.displayName) has no \(kind) to copy")
            }
            print(install.displayName, format, sets.base.lastPathComponent, sets.prototypes.map(\.lastPathComponent))
        }
    }

    /// A rack preset keeps its chains outside the rack device. Loading one has to rebuild them, or the
    /// track gets an empty rack that makes no sound.
    func testRackPresetsLoadWithTheirChains() throws {
        // Child order of each chain element in sets Live 12 and 13 save.
        let common = ["LomId", "Name", "IsSelected", "DeviceChain", "BranchSelectorRange", "IsSoloed", "SessionViewBranchWidth",
                      "IsHighlightedInSessionView", "SourceContext", "Color", "AutoColored", "AutoColorScheme",
                      "SoloActivatedInSessionMixer", "DevicesListWrapper"]
        let expected: [String: [String]] = [
            "InstrumentBranch": common + ["MixerDevice", "ZoneSettings"],
            "DrumBranch": common + ["MixerDevice", "BranchInfo"],
            "AudioEffectBranch": common + ["MixerDevice"],
            "ReturnBranch": common + ["MixerDevice"],
            "MidiEffectBranch": common + ["ZoneSettings", "MixerDevice"],
        ]
        for install in AbletonInstall.installed() {
            var checked = Set<URL>()
            for category in InstrumentCategory.allCases {
                for preset in install.presets(for: category).prefix(3) where checked.insert(preset).inserted {
                    let device = try LivePreset.loadDevice(from: preset)
                    let label = "\(install.name): \(preset.lastPathComponent)"
                    if device.name?.hasSuffix("GroupDevice") == true {
                        XCTAssertFalse(device.firstChild("Branches")?.childElements().isEmpty ?? true, "\(label) has no chains")
                    }
                    var sounds = 0
                    device.forEachDescendant { element in
                        guard let name = element.name else { return }
                        if let order = expected[name] {
                            XCTAssertEqual(element.childElements().compactMap(\.name), order, "\(label): \(name)")
                        }
                        if ["OriginalSimpler", "MultiSampler", "DrumSampler", "Operator", "UltraAnalog", "InstrumentVector",
                            "Drift", "InstrumentMeld", "Collision", "LoungeLizard", "StringStudio", "Tension"].contains(name) {
                            sounds += 1
                        }
                    }
                    XCTAssertGreaterThan(sounds, 0, "\(label) has no instrument inside")
                }
            }
            XCTAssertFalse(checked.isEmpty, install.displayName)
        }
    }

    func testImportFindsStemsMixdownAndMIDI() throws {
        let inputs = try TestFiles.makeSunoExport(in: root)
        let suno = try SunoImporter.load(inputs, workDirectory: root.appendingPathComponent("work"))

        XCTAssertEqual(suno.songName, "Empty Arcade")
        XCTAssertEqual(suno.detectedBPM, 104)
        XCTAssertEqual(suno.stems.count, 3)
        XCTAssertEqual(suno.mixdown?.name, "Empty Arcade")
        XCTAssertTrue(suno.stems[0].isMixdown, "mixdown sorts first")
        // Each Suno MIDI file is one stem, so the two-track "Pads" file is a single part.
        XCTAssertEqual(Set(suno.midiParts.map(\.name)), ["Lead Vocal", "Drum Kit", "Pads"])
        XCTAssertEqual(suno.midiParts.first { $0.name == "Pads" }?.notes.count, 2)
        XCTAssertTrue(try XCTUnwrap(suno.midiParts.first { $0.name == "Drum Kit" }).isDrums)
    }

    /// v0.4.0 built every set on DefaultLiveSet.als (12.0_12117) and borrowed its group track from Live 12.4's
    /// templates (12.0_12402), whose group tracks have freeze slots. Live 12 refused the result as corrupt.
    func testGroupBorrowedIntoAnOlderSetHasNoFreezeSlots() throws {
        var checked = 0
        for install in AbletonInstall.installed() {
            let base = try LiveSet(url: install.defaultLiveSet)
            let format = try XCTUnwrap(base.root.attribute(forName: "MinorVersion")?.stringValue)
            guard !LiveFileFormat.groupTracksHaveFreezeSlots(format),
                  !base.tracks.contains(where: { $0.name == "GroupTrack" }) else { continue }
            let sources = try install.groupTrackSources.map { try LiveSet(url: $0) }
            let donorSlots = sources.flatMap(\.tracks).first { $0.name == "GroupTrack" }?
                .at("DeviceChain/FreezeSequencer/ClipSlotList")?.childElements().count ?? 0
            XCTAssertGreaterThan(donorSlots, 0, "\(install.displayName): the donor group should have freeze slots")

            let builder = LiveSetBuilder(base: base, prototypeSources: sources)
            try builder.build([
                TrackPlan(name: "MIDI", color: 1, content: .group),
                TrackPlan(name: "Keys", color: 2, content: .midi(MIDIClipSource(name: "Keys", notes: [])), parent: 0),
            ], bpm: 120)

            let group = try XCTUnwrap(builder.set.regularTracks.first { $0.name == "GroupTrack" })
            XCTAssertEqual(group.at("DeviceChain/FreezeSequencer/ClipSlotList")?.childElements().count, 0, install.displayName)
            XCTAssertNotNil(group.at("DeviceChain/FreezeSequencer/ClipSlotList"), install.displayName)
            try assertStructurallyValid(builder.set)
            checked += 1
        }
        if checked == 0 { throw XCTSkip("No Live install with an older DefaultLiveSet.als to borrow a group into") }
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
        XCTAssertEqual(set.regularTracks.filter { $0.name == "MidiTrack" }.count, 3)
        XCTAssertEqual(set.regularTracks.filter { $0.name == "GroupTrack" }.count, 2)

        XCTAssertEqual(set.mainTrack?.at("DeviceChain/Mixer/Tempo/Manual")?.liveValue, "104")

        // The set is saved in the same format as the Core Library racks pasted into it; otherwise Live
        // upgrades the racks a second time and their instruments don't work.
        let format = try XCTUnwrap(ableton.presetFormat)
        XCTAssertEqual(set.root.attribute(forName: "MinorVersion")?.stringValue, format)
        XCTAssertEqual(set.mainTrack?.at("DeviceChain/DeviceChain/Devices")?.childCount, 0)

        // Audio clip points at the copied sample and has the right length (4 s at 104 BPM ≈ 6.93 beats).
        let vocals = try XCTUnwrap(set.regularTracks.first { LiveSet.trackName($0) == "Vocals" })
        let clip = try XCTUnwrap(vocals.descendants(named: "AudioClip").first)
        let path = try XCTUnwrap(clip.at("SampleRef/FileRef/Path")?.liveValue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        // Live resolves the project-relative sample paths only inside a folder it recognises as a project.
        var isFolder: ObjCBool = false
        let info = result.projectFolder.appendingPathComponent(ProjectBuilder.projectInfoFolderName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: info.path, isDirectory: &isFolder) && isFolder.boolValue,
                      "without Ableton Project Info every clip opens offline in Live 13")
        // Live shows the clip offline unless OriginalCrc matches the file.
        let crc = try XCTUnwrap(clip.at("SampleRef/FileRef/OriginalCrc")?.liveValue)
        XCTAssertEqual(crc, String(try XCTUnwrap(SampleCRC.crc(ofFileAt: URL(fileURLWithPath: path)))))
        XCTAssertNotEqual(crc, "0")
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

    func testFollowsTempoMapWithAutomationAndWarpMarkers() throws {
        let inputs = try TestFiles.makeSunoExport(in: root)
        var suno = try SunoImporter.load(inputs, workDirectory: root.appendingPathComponent("work"))
        // Pretend Suno's tempo drifts: 104 → 110 at beat 2 → 98 at beat 4.
        let map = TempoMap([MIDITempoEvent(beat: 0, bpm: 104), MIDITempoEvent(beat: 2, bpm: 110), MIDITempoEvent(beat: 4, bpm: 98)])
        suno.tempoMap = map
        for index in suno.midiParts.indices { suno.midiParts[index].tempoMap = map }
        var options = BuildOptions(songName: "Drift", bpm: 104, saveFolder: root)
        options.ableton = ableton

        let result = try ProjectBuilder.build(suno, options: options) { _ in }
        let set = try LiveSet(url: result.setURL)
        try assertStructurallyValid(set)

        let main = try XCTUnwrap(set.mainTrack)
        let tempoTarget = try XCTUnwrap(main.at("DeviceChain/Mixer/Tempo/AutomationTarget")?.attribute(forName: "Id")?.stringValue)
        let envelope = try XCTUnwrap(main.at("AutomationEnvelopes/Envelopes")?.childElements("AutomationEnvelope")
            .first { $0.at("EnvelopeTarget/PointeeId")?.liveValue == tempoTarget })
        let events = try XCTUnwrap(envelope.at("Automation/Events")).childElements("FloatEvent")
            .map { ($0.attribute(forName: "Time")!.stringValue!, $0.attribute(forName: "Value")!.stringValue!) }
        XCTAssertEqual(events.map(\.0), ["-63072000", "2", "2", "4", "4"])
        XCTAssertEqual(events.map(\.1), ["104", "104", "110", "110", "98"])
        XCTAssertEqual(main.at("DeviceChain/Mixer/Tempo/Manual")?.liveValue, "104")

        // The 4 s stems get a warp marker at each change, mapped through the tempo map.
        let vocals = try XCTUnwrap(set.regularTracks.first { LiveSet.trackName($0) == "Vocals" })
        let markers = try XCTUnwrap(vocals.descendants(named: "WarpMarkers").first).childElements("WarpMarker")
        XCTAssertEqual(markers.compactMap { Double($0.attribute(forName: "BeatTime")!.stringValue!) }.prefix(3), [0, 2, 4])
        let lastSec = Double(markers.last!.attribute(forName: "SecTime")!.stringValue!)!
        let lastBeat = Double(markers.last!.attribute(forName: "BeatTime")!.stringValue!)!
        XCTAssertEqual(lastSec, 4, accuracy: 1e-6)
        XCTAssertEqual(lastBeat, map.beat(atSeconds: 4), accuracy: 1e-6)

        // Constant tempo still writes a single tempo event.
        options.songName = "Steady"
        options.followTempoMap = false
        let steady = try LiveSet(url: ProjectBuilder.build(suno, options: options) { _ in }.setURL)
        let steadyMain = try XCTUnwrap(steady.mainTrack)
        let steadyEvents = steadyMain.at("AutomationEnvelopes/Envelopes")?.childElements("AutomationEnvelope")
            .first { $0.at("EnvelopeTarget/PointeeId")?.liveValue == tempoTarget }?.at("Automation/Events")?.childElements("FloatEvent")
        XCTAssertEqual(steadyEvents?.count, 1)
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

    /// Optional: run with SUNOLIVE_INPUTS="/path/a:/path/b" (colon-separated) to import and build a real Suno export.
    /// Set SUNOLIVE_OUTPUT to keep the built project somewhere other than a temp folder.
    func testBuildsRealExport() throws {
        guard let list = ProcessInfo.processInfo.environment["SUNOLIVE_INPUTS"] else {
            throw XCTSkip("Set SUNOLIVE_INPUTS to try a real Suno export")
        }
        let inputs = list.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        let suno = try SunoImporter.load(inputs, workDirectory: root.appendingPathComponent("work"))
        print("Song:", suno.songName ?? "-", "| BPM:", suno.detectedBPM ?? 0, suno.bpmSource ?? "", "| sig:", suno.timeSignature.map { "\($0.numerator)/\($0.denominator)" } ?? "-")
        for stem in suno.stems {
            print(String(format: "  audio %@%@ [%@] %.2fs", stem.isMixdown ? "(mixdown) " : "", stem.name, stem.category.displayName, stem.durationSeconds))
        }
        for part in suno.midiParts {
            print(String(format: "  midi  %@ [%@] %d notes, %.1f beats, first at %.2f", part.name, part.category.displayName, part.notes.count, part.lengthBeats, part.notes.first?.startBeat ?? 0))
        }
        suno.warnings.forEach { print("  warning:", $0) }
        if ProcessInfo.processInfo.environment["SUNOLIVE_DUMP_MIDI"] != nil {
            for url in try SunoImporter.collectFiles(inputs, workDirectory: root) where url.pathExtension == "mid" {
                let midi = try MIDIFile(url: url)
                let bpms = midi.tempos.map(\.bpm)
                print(url.lastPathComponent, "format", midi.format, "tpq", midi.ticksPerQuarter, "tempos", midi.tempos.count,
                      String(format: "bpm %.2f…%.2f last beat %.1f", bpms.min() ?? 0, bpms.max() ?? 0, midi.tempos.last?.beat ?? 0))
                for (i, t) in midi.tracks.enumerated() {
                    let keys = Set(t.notes.map(\.key)).sorted()
                    print("   #\(i) name=\(t.name ?? "-") inst=\(t.instrumentName ?? "-") prog=\(t.program.map(String.init) ?? "-") ch=\(t.channels.sorted()) notes=\(t.notes.count) keys=\(keys.prefix(12))\(keys.count > 12 ? "…" : "") first=\(t.notes.first?.startBeat ?? -1)")
                }
            }
        }

        let output = ProcessInfo.processInfo.environment["SUNOLIVE_OUTPUT"].map { URL(fileURLWithPath: $0) } ?? root!
        var options = BuildOptions(songName: suno.songName ?? "Real Export", bpm: suno.detectedBPM ?? 120, saveFolder: output)
        options.ableton = ableton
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

        // 1b. Items in a list have distinct ids. Live refuses the whole set otherwise ("Non-unique list ids").
        var lists: [String] = []
        set.root.forEachDescendant { element in
            let ids = element.childElements().compactMap { $0.attribute(forName: "Id")?.stringValue }
            if ids.count != Set(ids).count { lists.append(element.name ?? "?") }
        }
        XCTAssertTrue(lists.isEmpty, "lists with repeated ids: \(Set(lists).sorted())", file: file, line: line)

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

        // 5. Group tracks have freeze slots only in formats that allow them; Live 12.1 calls the set corrupt.
        let format = set.root.attribute(forName: "MinorVersion")?.stringValue
        if !LiveFileFormat.groupTracksHaveFreezeSlots(format) {
            for group in set.tracks.filter({ $0.name == "GroupTrack" }) {
                let slots = group.at("DeviceChain/FreezeSequencer/ClipSlotList")?.childElements().count ?? 0
                XCTAssertEqual(slots, 0, "\(LiveSet.trackName(group)) has freeze slots in a \(format ?? "?") set", file: file, line: line)
            }
        }
    }
}

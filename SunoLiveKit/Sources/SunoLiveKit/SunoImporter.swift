import AVFoundation
import Foundation

public struct AudioStem: Identifiable, Sendable {
    public let id: UUID
    public var url: URL
    public var name: String
    public var isMixdown: Bool
    public var category: InstrumentCategory
    public var sampleRate: Double
    public var frameCount: Int64
    public var channelCount: Int

    public var durationSeconds: Double { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }
}

public struct MIDIPart: Identifiable, Sendable {
    public let id: UUID
    public var sourceURL: URL
    public var name: String
    /// Positions in the source file's beats; use `notes(atBPM:)` for the project's grid.
    public var notes: [MIDINote]
    public var program: Int?
    public var isDrums: Bool
    public var category: InstrumentCategory
    public var tempoMap: TempoMap = .constant(120)
    /// For an extra part split off a Suno stem ("Bass (drum hits)"), the stem's category, so it sorts next to it.
    public var stemCategory: InstrumentCategory?

    public var lengthBeats: Double { notes.map(\.endBeat).max() ?? 0 }

    /// Notes re-timed onto a project's grid, keeping each note at the same moment in real time. The audio
    /// stems play at their original speed, so this keeps MIDI and audio lined up whether the project
    /// runs at one constant tempo or follows Suno's tempo map.
    public func notes(on grid: TempoMap) -> [MIDINote] {
        if grid == tempoMap { return notes }
        return notes.map { note in
            let start = grid.beat(atSeconds: tempoMap.seconds(atBeat: note.startBeat))
            let end = grid.beat(atSeconds: tempoMap.seconds(atBeat: note.endBeat))
            return MIDINote(key: note.key, velocity: note.velocity, startBeat: start,
                            durationBeats: max(end - start, 1.0 / 64), channel: note.channel)
        }
    }

    public func notes(atBPM bpm: Double) -> [MIDINote] { notes(on: .constant(bpm)) }
}

public struct SunoImport: Sendable {
    public var stems: [AudioStem] = []
    public var midiParts: [MIDIPart] = []
    public var detectedBPM: Double?
    /// Where the BPM came from, for display ("MIDI tempo", "file name").
    public var bpmSource: String?
    public var timeSignature: TimeSignature?
    /// Suno's tempo map when it isn't constant: the project can follow it with tempo automation.
    public var tempoMap: TempoMap?
    public var songName: String?
    public var warnings: [String] = []

    public init() {}

    public var mixdown: AudioStem? { stems.first { $0.isMixdown } }
    public var isEmpty: Bool { stems.isEmpty && midiParts.isEmpty }
}

public enum SunoImportError: Error, LocalizedError {
    case unzipFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unzipFailed(let name): "Could not unzip \(name)."
        }
    }
}

/// Turns a mix of dropped zips, folders, WAVs and MIDI files into stems + MIDI parts.
public enum SunoImporter {
    public static let audioExtensions: Set<String> = ["wav", "wave", "aif", "aiff", "flac", "mp3", "m4a", "caf"]
    public static let midiExtensions: Set<String> = ["mid", "midi", "smf"]

    public static func load(_ inputs: [URL], workDirectory: URL) throws -> SunoImport {
        var result = SunoImport()
        let files = try collectFiles(inputs, workDirectory: workDirectory)
        let song = guessSongName(inputs: inputs)
        result.songName = song

        // Audio stems
        var stems: [AudioStem] = []
        var tagged: [Bool] = []
        for url in files where audioExtensions.contains(url.pathExtension.lowercased()) {
            do {
                let file = try AVAudioFile(forReading: url)
                let base = url.deletingPathExtension().lastPathComponent
                let (name, isTagged) = partName(fromFilename: base, songName: song)
                stems.append(AudioStem(
                    id: UUID(), url: url, name: name, isMixdown: false,
                    category: InstrumentCategory.classify(name),
                    sampleRate: file.fileFormat.sampleRate,
                    frameCount: file.length,
                    channelCount: Int(file.fileFormat.channelCount)
                ))
                tagged.append(isTagged)
            } catch {
                result.warnings.append("Skipped audio \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if let index = mixdownIndex(stems: stems, tagged: tagged, songName: song) {
            stems[index].isMixdown = true
            if let song, !tagged[index] { stems[index].name = song }
        }
        result.stems = stems.sorted { lhs, rhs in
            if lhs.isMixdown != rhs.isMixdown { return lhs.isMixdown }
            if lhs.category != rhs.category { return lhs.category.sortOrder < rhs.category.sortOrder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        // MIDI parts
        var parts: [MIDIPart] = []
        for url in files where midiExtensions.contains(url.pathExtension.lowercased()) {
            do {
                let midi = try MIDIFile(url: url)
                if result.detectedBPM == nil, !midi.tempos.isEmpty {
                    let map = midi.tempoMap
                    if map.isConstant {
                        result.detectedBPM = roundedBPM(map.events[0].bpm)
                        result.bpmSource = "MIDI tempo"
                    } else {
                        let average = roundedBPM(map.averageBPM(over: midi.lastBeat))
                        result.detectedBPM = average
                        result.bpmSource = "MIDI tempo map (average)"
                        result.tempoMap = map
                        result.warnings.append(String(
                            format: "The MIDI tempo drifts between %.1f and %.1f BPM (average %@). Following Suno's tempo map puts the notes on Live's grid; a constant tempo keeps them in time with the audio but off the grid.",
                            map.bpmRange.lowerBound, map.bpmRange.upperBound, LiveNumber.format(average)
                        ))
                    }
                }
                if result.timeSignature == nil { result.timeSignature = midi.timeSignature }
                parts.append(contentsOf: midiParts(from: midi, url: url, songName: song))
            } catch {
                result.warnings.append("Skipped MIDI \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        disambiguateNames(&parts)
        if let map = result.tempoMap, parts.contains(where: { $0.tempoMap != map }) {
            result.warnings.append("Not every MIDI file has the same tempo map. The project follows the first one; the others are re-timed onto it.")
        }
        result.midiParts = parts.sorted { lhs, rhs in
            let (left, right) = (lhs.stemCategory ?? lhs.category, rhs.stemCategory ?? rhs.category)
            if left != right { return left.sortOrder < right.sortOrder }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        if result.detectedBPM == nil, let bpm = bpmFromNames(files.map(\.lastPathComponent) + inputs.map(\.lastPathComponent)) {
            result.detectedBPM = bpm
            result.bpmSource = "file name"
        }
        return result
    }

    // MARK: - File collection

    static func collectFiles(_ inputs: [URL], workDirectory: URL) throws -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        for input in inputs {
            try collect(input, workDirectory: workDirectory, into: &found, seen: &seen)
        }
        return found
    }

    private static func collect(_ url: URL, workDirectory: URL, into found: inout [URL], seen: inout Set<String>) throws {
        let name = url.lastPathComponent
        if name.hasPrefix(".") || name.hasPrefix("._") || name == "__MACOSX" { return }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }

        if isDirectory.boolValue {
            let children = (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try collect(child, workDirectory: workDirectory, into: &found, seen: &seen)
            }
            return
        }

        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            let destination = workDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent(url.deletingPathExtension().lastPathComponent, isDirectory: true)
            try unzip(url, to: destination)
            try collect(destination, workDirectory: workDirectory, into: &found, seen: &seen)
        } else if audioExtensions.contains(ext) || midiExtensions.contains(ext) {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted { found.append(url) }
        }
    }

    static func unzip(_ zip: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, destination.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SunoImportError.unzipFailed(zip.lastPathComponent) }
    }

    // MARK: - Naming

    /// Extracts a stem/part name from a file name such as `Empty Arcade (Vocals)` or `Empty Arcade - Drums`.
    /// `tagged` is false when nothing identifying could be split off (likely the full mixdown).
    public static func partName(fromFilename base: String, songName: String?) -> (name: String, tagged: Bool) {
        let trimmed = withoutCopySuffix(base)
        if let range = trimmed.range(of: #"\(([^()]+)\)\s*$"#, options: .regularExpression) {
            let inner = trimmed[range]
                .trimmingCharacters(in: CharacterSet(charactersIn: "() ").union(.whitespaces))
            if !inner.isEmpty { return (tidy(inner), true) }
        }
        if let song = songName, !song.isEmpty,
           trimmed.lowercased().hasPrefix(song.lowercased()) {
            let rest = String(trimmed.dropFirst(song.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " -_–—.").union(.whitespaces))
            if !rest.isEmpty { return (tidy(rest), true) }
        }
        // Suno's stem download numbers its files: "0 Lead Vocals", "3 Bass". Only 1–2 digits, so "808 Bass" stays.
        if let range = trimmed.range(of: #"^\d{1,2}[\s._\-]+(?=\D)"#, options: .regularExpression) {
            let rest = trimmed[range.upperBound...]
            if !rest.isEmpty { return (tidy(rest), true) }
        }
        return (tidy(trimmed), false)
    }

    /// Best guess at the song title from the dropped item names (e.g. `Empty Arcade.zip`, `Empty Arcade MIDI.zip`).
    public static func guessSongName(inputs: [URL]) -> String? {
        var candidates: [String] = []
        for url in inputs {
            let ext = url.pathExtension.lowercased()
            let isFile = audioExtensions.contains(ext) || midiExtensions.contains(ext) || ext == "zip"
            var base = withoutCopySuffix(isFile ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent)
            if audioExtensions.contains(ext) || midiExtensions.contains(ext),
               let paren = base.range(of: "(", options: .backwards) {
                base = String(base[..<paren.lowerBound])
            }
            var cleaned = base
            while true {
                let next = cleaned.replacingOccurrences(
                    of: #"[\s_\-]*[\(\[]?(midi|stems?|audio|wavs?|multitracks?|tracks|\d{2,3}(\.\d+)?\s*bpm)[\)\]]?\s*$"#,
                    with: "", options: [.regularExpression, .caseInsensitive]
                )
                if next == cleaned { break }
                cleaned = next
            }
            cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " -_–—.").union(.whitespaces))
            if !cleaned.isEmpty { candidates.append(tidy(cleaned)) }
        }
        guard !candidates.isEmpty else { return nil }
        let counts = Dictionary(candidates.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { lhs, rhs in
            lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key.count > rhs.key.count
        }?.key
    }

    /// Drops the marker a browser or Finder adds to a second copy of a download: `Song (1)`, `Song MIDI (1)-1`,
    /// `Song copy 2`. Without this, `Song (1).wav` reads as a stem called "1" instead of the mixdown.
    public static func withoutCopySuffix(_ name: String) -> String {
        var result = name.trimmingCharacters(in: .whitespaces)
        while true {
            let next = result.replacingOccurrences(
                of: #"(\s*\(\d{1,2}\)(-\d{1,2})?|\s+copy(\s+\d{1,2})?)$"#,
                with: "", options: [.regularExpression, .caseInsensitive]
            ).trimmingCharacters(in: .whitespaces)
            if next == result || next.isEmpty { return result }
            result = next
        }
    }

    private static func tidy<S: StringProtocol>(_ text: S) -> String {
        text.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func mixdownIndex(stems: [AudioStem], tagged: [Bool], songName: String?) -> Int? {
        let lowered = stems.map { withoutCopySuffix($0.url.deletingPathExtension().lastPathComponent).lowercased() }
        if let index = lowered.firstIndex(where: { name in
            ["mixdown", "full mix", "master", "fullmix"].contains { name.contains($0) }
        }) {
            return index
        }
        if let song = songName?.lowercased(), let index = lowered.firstIndex(of: song) {
            return index
        }
        let untagged = tagged.indices.filter { !tagged[$0] }
        if untagged.count == 1, tagged.filter({ $0 }).count >= 2 { return untagged[0] }
        return nil
    }

    // MARK: - MIDI

    private static func midiParts(from midi: MIDIFile, url: URL, songName: String?) -> [MIDIPart] {
        let base = url.deletingPathExtension().lastPathComponent
        let fromFile = partName(fromFilename: base, songName: songName)
        var parts = fromFile.tagged
            ? stemParts(from: midi, url: url, name: fromFile.name)
            : instrumentParts(from: midi, url: url, songName: songName, fileName: fromFile.name)
        for index in parts.indices {
            parts[index].notes = removeOverlaps(parts[index].notes)
            parts[index].tempoMap = midi.tempoMap
        }
        return parts.filter { !$0.notes.isEmpty }
    }

    /// A file named after one stem (Suno's `Song (Bass).mid`) is one part, however many tracks it holds:
    /// Suno splits each stem's transcription into fragments labelled with arbitrary GM instruments.
    /// Drum-channel hits inside a pitched stem (or pitched notes inside a drum stem) become a second part,
    /// so they don't play through the wrong instrument.
    private static func stemParts(from midi: MIDIFile, url: URL, name: String) -> [MIDIPart] {
        let all = midi.tracks.flatMap(\.notes)
        let drumNotes = all.filter { $0.channel == 9 }
        let pitchedNotes = all.filter { $0.channel != 9 }
        let stemCategory = InstrumentCategory.classify(name)
        let isDrumStem = stemCategory == .drums || stemCategory == .percussion
        let pitchedProgram = mostCommonProgram(in: midi.tracks.filter { $0.notes.contains { $0.channel != 9 } })

        func part(_ notes: [MIDINote], drums: Bool, primary: Bool) -> MIDIPart {
            let partName = primary ? name : "\(name) (\(drums ? "drum hits" : "pitched"))"
            let category: InstrumentCategory = primary
                ? InstrumentCategory.classify(name, isDrumChannel: drums, gmProgram: drums ? nil : pitchedProgram)
                : (drums ? .drums : pitchedProgram.map(InstrumentCategory.fromGMProgram) ?? .synth)
            var part = MIDIPart(id: UUID(), sourceURL: url, name: partName, notes: notes,
                                program: drums ? nil : pitchedProgram, isDrums: drums, category: category)
            part.stemCategory = primary ? nil : stemCategory
            return part
        }

        switch (drumNotes.isEmpty, pitchedNotes.isEmpty) {
        case (true, true): return []
        case (false, true): return [part(drumNotes, drums: true, primary: true)]
        case (true, false): return [part(pitchedNotes, drums: false, primary: true)]
        case (false, false):
            return isDrumStem
                ? [part(drumNotes, drums: true, primary: true), part(pitchedNotes, drums: false, primary: false)]
                : [part(pitchedNotes, drums: false, primary: true), part(drumNotes, drums: true, primary: false)]
        }
    }

    private static func mostCommonProgram(in tracks: [MIDITrackData]) -> Int? {
        let weighted = tracks.compactMap { track in track.program.map { ($0, track.notes.count) } }
        return Dictionary(weighted, uniquingKeysWith: +).max { $0.value < $1.value }?.key
    }

    /// Live doesn't allow two notes of the same pitch to overlap in a clip. Merging Suno's fragments can
    /// produce that, so exact duplicates are dropped and an earlier note is cut where the next one starts.
    static func removeOverlaps(_ notes: [MIDINote]) -> [MIDINote] {
        var result: [MIDINote] = []
        for (_, group) in Dictionary(grouping: notes, by: \.key) {
            let sorted = group.sorted { ($0.startBeat, -$0.durationBeats) < ($1.startBeat, -$1.durationBeats) }
            var kept: [MIDINote] = []
            for note in sorted {
                if var last = kept.last, note.startBeat < last.endBeat {
                    if note.startBeat - last.startBeat < 1e-6 { continue } // same onset: keep the longer one
                    last.durationBeats = note.startBeat - last.startBeat
                    kept[kept.count - 1] = last
                }
                kept.append(note)
            }
            result += kept
        }
        return result.sorted { ($0.startBeat, $0.key) < ($1.startBeat, $1.key) }
    }

    /// Any other MIDI file: one part per instrument track (format 0 files are split by channel).
    private static func instrumentParts(from midi: MIDIFile, url: URL, songName: String?, fileName: String) -> [MIDIPart] {
        var noteTracks = midi.tracks.filter { !$0.notes.isEmpty }

        // A format-0 file carries every instrument on one track: split it by channel.
        if noteTracks.count == 1, noteTracks[0].channels.count > 1 {
            let only = noteTracks[0]
            noteTracks = only.channels.sorted().map { channel in
                MIDITrackData(
                    name: channel == 9 ? "Drums" : "Channel \(channel + 1)",
                    instrumentName: nil, program: nil,
                    notes: only.notes.filter { $0.channel == channel }
                )
            }
        }

        return noteTracks.enumerated().map { index, track in
            let trackName = track.name.flatMap { name -> String? in
                let lowered = name.lowercased()
                if lowered == songName?.lowercased() || lowered.hasPrefix("track ") || lowered == "untitled" { return nil }
                return tidy(name)
            }
            let name: String
            if noteTracks.count == 1 {
                name = trackName ?? track.instrumentName ?? fileName
            } else {
                name = trackName ?? track.instrumentName
                    ?? track.program.flatMap(GeneralMIDI.programName)
                    ?? "\(fileName) \(index + 1)"
            }
            let isDrums = track.usesDrumChannel
            return MIDIPart(
                id: UUID(), sourceURL: url, name: name, notes: track.notes,
                program: track.program, isDrums: isDrums,
                category: InstrumentCategory.classify(name, isDrumChannel: isDrums, gmProgram: track.program)
            )
        }
    }

    /// Two parts called "Synth Pad" become "Synth Pad (Lead 2 (sawtooth))" and "Synth Pad (Synth Strings 1)".
    static func disambiguateNames(_ parts: inout [MIDIPart]) {
        let groups = Dictionary(grouping: parts.indices, by: { parts[$0].name.lowercased() })
        for (_, indices) in groups where indices.count > 1 {
            var used = Set<String>()
            for (n, index) in indices.enumerated() {
                var candidate = parts[index].name
                if let program = parts[index].program, let gm = GeneralMIDI.programName(program), !parts[index].isDrums {
                    candidate += " (\(gm))"
                }
                if used.contains(candidate.lowercased()) || candidate == parts[index].name {
                    candidate = "\(parts[index].name) \(n + 1)"
                }
                used.insert(candidate.lowercased())
                parts[index].name = candidate
            }
        }
    }

    static func bpmFromNames(_ names: [String]) -> Double? {
        for name in names {
            if let range = name.range(of: #"(\d{2,3}(\.\d+)?)\s*bpm"#, options: [.regularExpression, .caseInsensitive]) {
                let digits = name[range].replacingOccurrences(of: #"[^0-9.]"#, with: "", options: .regularExpression)
                if let value = Double(digits), (40...300).contains(value) { return value }
            }
        }
        return nil
    }
}

extension SunoImporter {
    /// Two decimals, snapped to a whole number when it's within 0.05 of one.
    static func roundedBPM(_ bpm: Double) -> Double {
        let whole = bpm.rounded()
        return abs(bpm - whole) < 0.05 ? whole : (bpm * 100).rounded() / 100
    }
}

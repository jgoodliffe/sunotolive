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
    public var notes: [MIDINote]
    public var program: Int?
    public var isDrums: Bool
    public var category: InstrumentCategory

    public var lengthBeats: Double { notes.map(\.endBeat).max() ?? 0 }
}

public struct SunoImport: Sendable {
    public var stems: [AudioStem] = []
    public var midiParts: [MIDIPart] = []
    public var detectedBPM: Double?
    /// Where the BPM came from, for display ("MIDI tempo", "file name").
    public var bpmSource: String?
    public var timeSignature: TimeSignature?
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
                if result.detectedBPM == nil, let bpm = midi.initialBPM {
                    result.detectedBPM = (bpm * 100).rounded() / 100
                    result.bpmSource = "MIDI tempo"
                }
                if midi.hasTempoChanges {
                    result.warnings.append("\(url.lastPathComponent) has tempo changes; only the first tempo is used.")
                }
                if result.timeSignature == nil { result.timeSignature = midi.timeSignature }
                parts.append(contentsOf: midiParts(from: midi, url: url, songName: song))
            } catch {
                result.warnings.append("Skipped MIDI \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        disambiguateNames(&parts)
        result.midiParts = parts.sorted { lhs, rhs in
            if lhs.category != rhs.category { return lhs.category.sortOrder < rhs.category.sortOrder }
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
        let trimmed = base.trimmingCharacters(in: .whitespaces)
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
        return (tidy(trimmed), false)
    }

    /// Best guess at the song title from the dropped item names (e.g. `Empty Arcade.zip`, `Empty Arcade MIDI.zip`).
    public static func guessSongName(inputs: [URL]) -> String? {
        var candidates: [String] = []
        for url in inputs {
            var base = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension.lowercased()
            if audioExtensions.contains(ext) || midiExtensions.contains(ext),
               let paren = base.range(of: "(", options: .backwards) {
                base = String(base[..<paren.lowerBound])
            }
            var cleaned = base
            while true {
                let next = cleaned.replacingOccurrences(
                    of: #"[\s_\-]*[\(\[]?(midi|stems?|audio|wavs?|multitracks?|tracks)[\)\]]?\s*$"#,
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

    private static func tidy<S: StringProtocol>(_ text: S) -> String {
        text.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func mixdownIndex(stems: [AudioStem], tagged: [Bool], songName: String?) -> Int? {
        let lowered = stems.map { $0.url.deletingPathExtension().lastPathComponent.lowercased() }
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

        let base = url.deletingPathExtension().lastPathComponent
        let fromFile = partName(fromFilename: base, songName: songName)

        return noteTracks.enumerated().map { index, track in
            let trackName = track.name.flatMap { name -> String? in
                let lowered = name.lowercased()
                if lowered == songName?.lowercased() || lowered.hasPrefix("track ") || lowered == "untitled" { return nil }
                return tidy(name)
            }
            let name: String
            if noteTracks.count == 1 {
                name = fromFile.tagged ? fromFile.name : (trackName ?? track.instrumentName ?? fromFile.name)
            } else {
                name = trackName ?? track.instrumentName
                    ?? track.program.flatMap(GeneralMIDI.programName)
                    ?? "\(fromFile.name) \(index + 1)"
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

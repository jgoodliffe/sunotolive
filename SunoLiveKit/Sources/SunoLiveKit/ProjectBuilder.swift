import Foundation

/// Where a MIDI part's instrument comes from.
public enum SoundChoice: Hashable, Sendable {
    /// Best-matching template track if a template is loaded, otherwise a Core Library preset.
    case automatic
    case none
    case templateTrack(Int)
    case corePreset(URL)
}

public struct BuildOptions {
    public var songName: String
    public var bpm: Double
    public var timeSignature: TimeSignature = .fourFour
    public var saveFolder: URL
    public var ableton: AbletonInstall?
    public var template: LiveTemplate?

    // What to take from the template.
    public var copyInstruments = true
    public var copyEffects = true
    public var copyReturns = true
    public var copyMainEffects = true
    public var copyLevels = true

    // Layout.
    public var useGroups = true
    public var includeMixdown = true
    public var muteMixdown = true
    public var armMIDITracks = false

    // Timing.
    /// Follow the import's tempo map with tempo automation (when it has one), instead of `bpm`.
    public var followTempoMap = true
    /// Snap MIDI notes that sit close to a 1/16 line onto it.
    public var snapMIDI = true

    /// Per-MIDI-part overrides, keyed by `MIDIPart.id`.
    public var soundChoices: [UUID: SoundChoice] = [:]

    public init(songName: String, bpm: Double, saveFolder: URL) {
        self.songName = songName
        self.bpm = bpm
        self.saveFolder = saveFolder
    }
}

public struct BuildResult: Sendable {
    public let projectFolder: URL
    public let setURL: URL
}

public enum ProjectBuildError: Error, LocalizedError {
    case nothingToBuild
    case noBaseSet
    case projectExists(String)

    public var errorDescription: String? {
        switch self {
        case .nothingToBuild: "Add some Suno stems or MIDI first."
        case .noBaseSet: "Ableton Live wasn't found. Install Live or choose one of your own projects as a template."
        case .projectExists(let path): "\(path) already exists. Pick a different song name."
        }
    }
}

/// Creates `<Song> Project/` with copied samples and a ready-to-open `<Song>.als`.
public enum ProjectBuilder {
    /// The folder that marks a folder as a Live project.
    public static let projectInfoFolderName = "Ableton Project Info"

    public static let audioGroupColor = 16
    public static let midiGroupColor = 8
    public static let mixdownColor = 20

    /// "Empty Arcade" → "Empty Arcade 2" when "Empty Arcade Project" already exists.
    public static func uniqueSongName(_ song: String, in folder: URL) -> String {
        let base = sanitizedFileName(song)
        var name = base
        var counter = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(name) Project").path) {
            name = "\(base) \(counter)"
            counter += 1
        }
        return name
    }

    public static func build(_ suno: SunoImport, options: BuildOptions, log: (String) -> Void) throws -> BuildResult {
        guard !suno.isEmpty else { throw ProjectBuildError.nothingToBuild }
        let fileManager = FileManager.default
        let song = sanitizedFileName(options.songName.isEmpty ? (suno.songName ?? "Suno Song") : options.songName)
        let projectFolder = options.saveFolder.appendingPathComponent("\(song) Project", isDirectory: true)
        guard !fileManager.fileExists(atPath: projectFolder.path) else {
            throw ProjectBuildError.projectExists(projectFolder.path)
        }

        // Base set, plus sets to copy track types from that the base doesn't have. Without a template these
        // all share the Core Library presets' file format (see `AbletonInstall.buildSets()`).
        let base: LiveSet
        var sourceURLs: [URL] = []
        let installSets = options.ableton?.buildSets()
        if let template = options.template {
            base = try LiveSet(url: template.url) // fresh copy; the template object stays untouched
            if let installSets { sourceURLs = [installSets.base] + installSets.prototypes }
        } else if let installSets {
            base = try LiveSet(url: installSets.base)
            sourceURLs = installSets.prototypes
        } else {
            throw ProjectBuildError.noBaseSet
        }
        var needed: Set<String> = ["AudioTrack", "MidiTrack"]
        if options.useGroups { needed.insert("GroupTrack") }
        needed.subtract(base.tracks.compactMap(\.name))
        var prototypeSources: [LiveSet] = []
        for url in sourceURLs where !needed.isEmpty {
            guard let source = try? LiveSet(url: url) else { continue }
            let supplies = needed.intersection(source.tracks.compactMap(\.name))
            guard !supplies.isEmpty else { continue }
            prototypeSources.append(source)
            needed.subtract(supplies)
        }

        let builder = LiveSetBuilder(base: base, prototypeSources: prototypeSources)
        if options.template != nil {
            if !options.copyReturns { builder.removeReturnTracks() }
            if !options.copyMainEffects { builder.clearMainDevices() }
        } else {
            builder.clearMainDevices() // Live's 8-track template has a Utility on the main track
        }

        // Live only treats a folder as a project if it has an "Ableton Project Info" folder. Clips point
        // at their samples relative to the project, so without it Live 13 can't find any of them: every clip
        // shows "Sample Offline" and Log.txt says "The file … could not be opened".
        try fileManager.createDirectory(at: projectFolder.appendingPathComponent(Self.projectInfoFolderName, isDirectory: true),
                                        withIntermediateDirectories: true)
        let samplesFolder = projectFolder.appendingPathComponent("Samples/Imported", isDirectory: true)
        try fileManager.createDirectory(at: samplesFolder, withIntermediateDirectories: true)

        // The project's beat grid: Suno's tempo map, or one constant tempo.
        let grid: TempoMap
        if options.followTempoMap, let map = suno.tempoMap {
            grid = map
            let range = map.bpmRange
            log(String(format: "TEMPO follows Suno's tempo map: %d changes, %.1f–%.1f BPM", map.changes.count, range.lowerBound, range.upperBound))
        } else {
            grid = .constant(options.bpm)
            log("TEMPO \(LiveNumber.format(options.bpm)) BPM")
        }

        var plans: [TrackPlan] = []

        // Audio stems (mixdown first).
        let stems = suno.stems.filter { options.includeMixdown || !$0.isMixdown }
        if !stems.isEmpty {
            var parent: Int?
            if options.useGroups {
                plans.append(TrackPlan(name: "Audio", color: audioGroupColor, content: .group))
                parent = plans.count - 1
            }
            for stem in stems {
                let destination = uniqueURL(samplesFolder.appendingPathComponent(stem.url.lastPathComponent))
                try fileManager.copyItem(at: stem.url, to: destination)
                let size = (try? fileManager.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
                let source = AudioClipSource(
                    name: stem.name, fileURL: destination,
                    relativePath: "Samples/Imported/\(destination.lastPathComponent)",
                    sampleRate: stem.sampleRate, frameCount: stem.frameCount, fileSize: size
                )
                var plan = TrackPlan(
                    name: stem.name,
                    color: stem.isMixdown ? mixdownColor : stem.category.liveColorIndex,
                    content: .audio(source), parent: parent
                )
                plan.muted = stem.isMixdown && options.muteMixdown
                plans.append(plan)
                let note = stem.isMixdown ? (plan.muted ? " (mixdown, muted)" : " (mixdown)") : ""
                log("AUDIO \(stem.name)\(note) — \(formatDuration(stem.durationSeconds))")
            }
        }

        // MIDI parts.
        if !suno.midiParts.isEmpty {
            var parent: Int?
            if options.useGroups {
                plans.append(TrackPlan(name: "MIDI", color: midiGroupColor, content: .group))
                parent = plans.count - 1
            }
            for part in suno.midiParts {
                let sound = resolveSound(for: part, options: options)
                var notes = part.notes(on: grid)
                var snapNote = ""
                if options.snapMIDI {
                    let snapped = MIDIQuantizer.snap(notes)
                    notes = snapped.notes
                    let percent = notes.isEmpty ? 0 : Int((Double(snapped.onGrid) / Double(notes.count) * 100).rounded())
                    snapNote = ", \(percent)% on the 1/16 grid"
                }
                var plan = TrackPlan(
                    name: part.name, color: part.category.liveColorIndex,
                    content: .midi(MIDIClipSource(name: part.name, notes: notes)), parent: parent
                )
                plan.devices = sound.devices
                plan.volume = sound.volume
                plan.pan = sound.pan
                plan.armed = options.armMIDITracks
                plans.append(plan)
                log("MIDI  \(part.name) (\(notes.count) notes\(snapNote)) -> \(sound.summary)")
            }
        }

        try builder.build(plans, tempo: grid, timeSignature: options.timeSignature)
        let setURL = projectFolder.appendingPathComponent("\(song).als")
        try builder.set.write(to: setURL)
        log("Done. Open the .als inside the project folder.")
        return BuildResult(projectFolder: projectFolder, setURL: setURL)
    }

    // MARK: - Sounds

    struct ResolvedSound {
        var devices: [XMLElement] = []
        var volume: Double?
        var pan: Double?
        var summary: String
    }

    static func resolveSound(for part: MIDIPart, options: BuildOptions) -> ResolvedSound {
        switch options.soundChoices[part.id] ?? .automatic {
        case .none:
            return ResolvedSound(summary: "no instrument")
        case .templateTrack(let id):
            if let template = options.template, let track = template.tracks.first(where: { $0.id == id }) {
                return fromTemplate(template, track: track, options: options)
            }
            return ResolvedSound(summary: "no instrument (template track missing)")
        case .corePreset(let url):
            return fromPreset(url)
        case .automatic:
            if let template = options.template, options.copyInstruments || options.copyEffects,
               let match = template.bestMatch(name: part.name, category: part.category, isMIDI: true) {
                return fromTemplate(template, track: match, options: options)
            }
            if let url = options.ableton?.defaultPreset(for: part.category) {
                return fromPreset(url)
            }
            return ResolvedSound(summary: "no instrument (Live's Core Library not found)")
        }
    }

    private static func fromTemplate(_ template: LiveTemplate, track: TemplateTrack, options: BuildOptions) -> ResolvedSound {
        let parts = template.devices(for: track)
        var resolved = ResolvedSound(summary: "")
        var pieces: [String] = []
        if options.copyInstruments, !parts.sound.isEmpty {
            resolved.devices += parts.sound
            pieces.append("sound \"\(parts.sound.map(LiveDevices.displayName).joined(separator: ", "))\" from your template")
        }
        if options.copyEffects, !parts.effects.isEmpty {
            resolved.devices += parts.effects
            pieces.append("effects: \(parts.effects.map(LiveDevices.displayName).joined(separator: ", "))")
        }
        if options.copyLevels {
            resolved.volume = track.volume
            resolved.pan = track.pan
        }
        resolved.summary = pieces.isEmpty ? "nothing copied from \"\(track.name)\"" : pieces.joined(separator: " + ")
        return resolved
    }

    private static func fromPreset(_ url: URL) -> ResolvedSound {
        do {
            let device = try LivePreset.loadDevice(from: url)
            return ResolvedSound(devices: [device], summary: "\"\(url.deletingPathExtension().lastPathComponent)\" from Core Library")
        } catch {
            return ResolvedSound(summary: "no instrument (couldn't load \(url.lastPathComponent): \(error.localizedDescription))")
        }
    }

    // MARK: - Helpers

    static func sanitizedFileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Suno Song" : cleaned
    }

    private static func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var counter = 2
        let base = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(base) \(counter)")
                .appendingPathExtension(url.pathExtension)
            counter += 1
        }
        return candidate
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

extension BuildOptions: @unchecked Sendable {}

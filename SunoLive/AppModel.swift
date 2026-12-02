import AppKit
import Observation
import SunoLiveKit

@MainActor
@Observable
final class AppModel {
    // 1. Input
    private(set) var inputs: [URL] = []
    private(set) var suno = SunoImport()

    // 2. Settings
    var songName = ""
    var bpmText = ""
    private(set) var bpmHint = AppModel.defaultBPMHint
    var saveFolder: URL {
        didSet { UserDefaults.standard.set(saveFolder.path, forKey: Keys.saveFolder) }
    }
    private(set) var installs: [AbletonInstall]
    var ableton: AbletonInstall? {
        didSet { UserDefaults.standard.set(ableton?.appURL.path, forKey: Keys.abletonApp) }
    }

    // Template
    private(set) var template: LiveTemplate?
    var copyInstruments = true
    var copyEffects = true
    var copyReturns = true
    var copyMainEffects = true
    var copyLevels = true

    // Layout
    var useGroups = true
    var muteMixdown = true
    var armMIDITracks = false
    var openInLiveWhenDone = false

    // Timing
    var followTempoMap = true
    var snapMIDI = true

    var soundChoices: [UUID: SoundChoice] = [:]
    var isShowingSoundPicker = false

    // 3. Build
    private(set) var log: [String] = [AppModel.readyMessage]
    private(set) var isBusy = false
    private(set) var lastResult: BuildResult?

    private var songNameIsAutomatic = true
    private var presetCache: [InstrumentCategory: [URL]] = [:]
    private let workDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SunoLive-\(UUID().uuidString)", isDirectory: true)

    private static let readyMessage = "Ready. Add your Suno stems and/or MIDI to begin."
    private static let defaultBPMHint = "(detected automatically when you add files)"
    private enum Keys {
        static let saveFolder = "saveFolder"
        static let abletonApp = "abletonApp"
    }

    init() {
        let defaults = UserDefaults.standard
        saveFolder = defaults.string(forKey: Keys.saveFolder).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Ableton Projects", isDirectory: true)
        installs = AbletonInstall.installed()
        let savedApp = defaults.string(forKey: Keys.abletonApp)
        ableton = installs.first { $0.appURL.path == savedApp } ?? installs.first
    }

    // MARK: - Derived

    var bpm: Double? {
        guard let value = Double(bpmText.replacingOccurrences(of: ",", with: ".")), (20...999).contains(value) else { return nil }
        return value
    }

    /// True when the import has a drifting tempo map and the project will follow it.
    var followsTempoMap: Bool { followTempoMap && suno.tempoMap != nil }

    var tempoMapDescription: String? {
        guard let map = suno.tempoMap else { return nil }
        return String(format: "%.1f–%.1f BPM, %d changes", map.bpmRange.lowerBound, map.bpmRange.upperBound, map.changes.count)
    }

    var canBuild: Bool { !suno.isEmpty && bpm != nil && !isBusy && (ableton != nil || template != nil) }

    var templateSummary: String? { template?.summary }

    var templateMIDITracks: [TemplateTrack] {
        template?.tracks.filter { $0.isMIDI && !$0.soundNames.isEmpty } ?? []
    }

    // MARK: - Input

    func add(_ urls: [URL]) {
        let fresh = urls.filter { !inputs.contains($0) }
        guard !fresh.isEmpty else { return }
        inputs += fresh
        reloadInputs()
    }

    func clearInputs() {
        inputs = []
        suno = SunoImport()
        soundChoices = [:]
        songName = ""
        songNameIsAutomatic = true
        bpmText = ""
        bpmHint = Self.defaultBPMHint
        log = [Self.readyMessage]
    }

    func songNameEdited() { songNameIsAutomatic = false }

    private func reloadInputs() {
        let inputs = inputs
        let workDirectory = workDirectory
        isBusy = true
        bpmHint = "detecting BPM…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SunoImporter.load(inputs, workDirectory: workDirectory) }
            }.value
            isBusy = false
            switch result {
            case .success(let imported): apply(imported)
            case .failure(let error):
                bpmHint = Self.defaultBPMHint
                append("Error reading files: \(error.localizedDescription)")
            }
        }
    }

    private func apply(_ imported: SunoImport) {
        suno = imported
        soundChoices = soundChoices.filter { id, _ in imported.midiParts.contains { $0.id == id } }

        if songNameIsAutomatic {
            songName = ProjectBuilder.uniqueSongName(imported.songName ?? "Suno Song", in: saveFolder)
        }
        if let detected = imported.detectedBPM {
            bpmText = Self.format(detected)
            bpmHint = "detected \(Self.format(detected)) from \(imported.bpmSource ?? "files")"
        } else {
            if bpmText.isEmpty { bpmText = "120" }
            bpmHint = "no tempo found in the files — check this"
        }

        append("Found \(imported.stems.count) audio stem(s) and \(imported.midiParts.count) MIDI part(s).")
        if let mixdown = imported.mixdown { append("Mixdown: \(mixdown.name)") }
        for warning in imported.warnings { append("Warning: \(warning)") }
    }

    // MARK: - Template

    func loadTemplate(_ url: URL) {
        isBusy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try LiveTemplate(url: url) }
            }.value
            isBusy = false
            switch result {
            case .success(let loaded):
                template = loaded
                soundChoices = [:]
                append("Template: \(loaded.summary)")
            case .failure(let error):
                append("Couldn't read \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    func clearTemplate() {
        template = nil
        soundChoices = soundChoices.filter { _, choice in
            if case .templateTrack = choice { return false }
            return true
        }
    }

    // MARK: - Sounds

    func presets(for category: InstrumentCategory) -> [URL] {
        if let cached = presetCache[category] { return cached }
        let found = ableton?.presets(for: category) ?? []
        presetCache[category] = found
        return found
    }

    /// What `.automatic` will pick for a part, for display in the sound picker.
    func automaticDescription(for part: MIDIPart) -> String {
        if let template, copyInstruments || copyEffects,
           let match = template.bestMatch(name: part.name, category: part.category, isMIDI: true) {
            return "Template: \(match.name) — \(match.soundSummary)"
        }
        if let preset = presets(for: part.category).first {
            return "Core Library: \(preset.deletingPathExtension().lastPathComponent)"
        }
        return "No instrument"
    }

    // MARK: - Build

    func build() {
        guard let bpm else {
            append("Enter a BPM between 20 and 999.")
            return
        }
        var options = BuildOptions(songName: songName, bpm: bpm, saveFolder: saveFolder)
        options.timeSignature = suno.timeSignature ?? .fourFour
        options.ableton = ableton
        options.template = template
        options.copyInstruments = copyInstruments
        options.copyEffects = copyEffects
        options.copyReturns = copyReturns
        options.copyMainEffects = copyMainEffects
        options.copyLevels = copyLevels
        options.useGroups = useGroups
        options.muteMixdown = muteMixdown
        options.armMIDITracks = armMIDITracks
        options.soundChoices = soundChoices
        options.followTempoMap = followTempoMap
        options.snapMIDI = snapMIDI

        let suno = suno
        let openAfter = openInLiveWhenDone
        isBusy = true
        append(followsTempoMap
            ? "Building \"\(songName)\", following Suno's tempo map…"
            : "Building \"\(songName)\" at \(Self.format(bpm)) BPM…")

        Task {
            let (result, lines) = await Task.detached(priority: .userInitiated) { () -> (Result<BuildResult, Error>, [String]) in
                var lines: [String] = []
                let result = Result {
                    try FileManager.default.createDirectory(at: options.saveFolder, withIntermediateDirectories: true)
                    return try ProjectBuilder.build(suno, options: options) { lines.append($0) }
                }
                return (result, lines)
            }.value
            isBusy = false
            lines.forEach(append)
            switch result {
            case .success(let built):
                lastResult = built
                if openAfter { openInLive() }
                // Ready for another build without clobbering this one.
                if songNameIsAutomatic { songName = ProjectBuilder.uniqueSongName(suno.songName ?? songName, in: saveFolder) }
            case .failure(let error):
                append("Build failed: \(error.localizedDescription)")
            }
        }
    }

    func revealProject() {
        guard let result = lastResult else { return }
        NSWorkspace.shared.activateFileViewerSelecting([result.setURL])
    }

    func openInLive() {
        guard let result = lastResult else { return }
        if let app = ableton?.appURL {
            NSWorkspace.shared.open([result.setURL], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(result.setURL)
        }
    }

    // MARK: - Helpers

    private func append(_ line: String) { log.append(line) }

    static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
    }
}

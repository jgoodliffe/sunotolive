import AppKit
import Observation
import SunoLiveKit

@MainActor
@Observable
final class AppModel {
    // Input
    private(set) var inputs: [URL] = []
    private(set) var suno = SunoImport()

    // Project
    var songName = ""
    var bpmText = ""
    var saveFolder: URL {
        didSet { defaults.set(saveFolder.path, forKey: Keys.saveFolder) }
    }
    private(set) var installs: [AbletonInstall]
    var ableton: AbletonInstall? {
        didSet {
            defaults.set(ableton?.appURL.path, forKey: Keys.abletonApp)
            presetCache = [:]
        }
    }

    // Sounds from the user's own set
    private(set) var template: LiveTemplate?
    var copyInstruments = true
    var copyEffects = true
    var copyReturns = true
    var copyMainEffects = true
    var copyLevels = true
    var soundChoices: [UUID: SoundChoice] = [:]

    // Layout (remembered between launches)
    var useGroups: Bool { didSet { defaults.set(useGroups, forKey: Keys.useGroups) } }
    var muteMixdown: Bool { didSet { defaults.set(muteMixdown, forKey: Keys.muteMixdown) } }
    var armMIDITracks: Bool { didSet { defaults.set(armMIDITracks, forKey: Keys.armMIDITracks) } }
    var openInLiveWhenDone: Bool { didSet { defaults.set(openInLiveWhenDone, forKey: Keys.openInLive) } }

    // Timing
    var followTempoMap = true
    var snapMIDI = true

    // Activity
    private(set) var log: [String] = []
    /// What the app is doing right now ("Reading files…", "Building…"), or nil when idle.
    private(set) var busyMessage: String?
    private(set) var lastResult: BuildResult?
    private(set) var lastError: String?

    private var songNameIsAutomatic = true
    private var presetCache: [InstrumentCategory: [URL]] = [:]
    private let defaults = UserDefaults.standard
    private let workDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SunoLive-\(UUID().uuidString)", isDirectory: true)

    private enum Keys {
        static let saveFolder = "saveFolder"
        static let abletonApp = "abletonApp"
        static let useGroups = "useGroups"
        static let muteMixdown = "muteMixdown"
        static let armMIDITracks = "armMIDITracks"
        static let openInLive = "openInLiveWhenDone"
    }

    static let repositoryURL = URL(string: "https://github.com/jgoodliffe/sunotolive")!
    static let issuesURL = URL(string: "https://github.com/jgoodliffe/sunotolive/issues/new")!
    static let audioTypes = ["zip", "wav", "aif", "aiff", "flac", "mp3", "m4a", "mid", "midi"]

    init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [Keys.useGroups: true, Keys.muteMixdown: true, Keys.armMIDITracks: false, Keys.openInLive: false])
        saveFolder = defaults.string(forKey: Keys.saveFolder).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? ProjectLocation.defaultSaveFolder
        useGroups = defaults.bool(forKey: Keys.useGroups)
        muteMixdown = defaults.bool(forKey: Keys.muteMixdown)
        armMIDITracks = defaults.bool(forKey: Keys.armMIDITracks)
        openInLiveWhenDone = defaults.bool(forKey: Keys.openInLive)
        let found = AbletonInstall.installed()
        let savedApp = defaults.string(forKey: Keys.abletonApp)
        installs = found
        ableton = found.first { $0.appURL.path == savedApp } ?? found.first
    }

    // MARK: - Derived

    var isBusy: Bool { busyMessage != nil }

    var bpm: Double? {
        guard let value = Double(bpmText.replacingOccurrences(of: ",", with: ".")), (20...999).contains(value) else { return nil }
        return value
    }

    /// True when the import has a drifting tempo map and the project will follow it.
    var followsTempoMap: Bool { followTempoMap && suno.tempoMap != nil }

    var tempoRange: String? {
        guard let map = suno.tempoMap else { return nil }
        return String(format: "%.1f–%.1f BPM", map.bpmRange.lowerBound, map.bpmRange.upperBound)
    }

    var tempoChangeCount: Int { suno.tempoMap?.changes.count ?? 0 }

    var canBuild: Bool { !suno.isEmpty && (bpm != nil || followsTempoMap) && !isBusy && (ableton != nil || template != nil) }

    /// Why the Build button is disabled, for its tooltip and the footer.
    var buildBlocker: String? {
        if suno.isEmpty { return "Add a Suno export to begin" }
        if ableton == nil && template == nil { return "Choose your Ableton Live app in Project settings" }
        if bpm == nil && !followsTempoMap { return "Enter a tempo between 20 and 999 BPM" }
        return nil
    }

    /// Set when the save folder is one macOS guards (Documents, Desktop, iCloud…), where Live can open
    /// the set but may not be allowed to read its samples.
    var saveFolderWarning: String? {
        guard let place = ProjectLocation.protectedFolderName(for: saveFolder) else { return nil }
        return "Live needs access to your \(place) folder to read the samples saved here, or the clips open offline. "
            + "Allow it in System Settings › Privacy & Security › Files & Folders, or save to ~/Music/Ableton."
    }

    var visibleStems: [AudioStem] { suno.stems }

    var trackCount: Int {
        suno.stems.count + suno.midiParts.count + (useGroups ? (suno.stems.isEmpty ? 0 : 1) + (suno.midiParts.isEmpty ? 0 : 1) : 0)
    }

    var songLength: Double { suno.stems.map(\.durationSeconds).max() ?? 0 }

    var templateMIDITracks: [TemplateTrack] {
        template?.tracks.filter { $0.isMIDI && !$0.soundNames.isEmpty } ?? []
    }

    // MARK: - Input

    func add(_ urls: [URL]) {
        let fresh = urls.filter { !inputs.contains($0) }
        guard !fresh.isEmpty else { return }
        inputs += fresh
        lastResult = nil
        reloadInputs()
    }

    func chooseFiles() { add(Panels.chooseFiles(types: Self.audioTypes)) }

    func chooseFolder() {
        if let folder = Panels.chooseFolder(prompt: "Add") { add([folder]) }
    }

    func clearInputs() {
        inputs = []
        suno = SunoImport()
        soundChoices = [:]
        songName = ""
        songNameIsAutomatic = true
        bpmText = ""
        lastResult = nil
        lastError = nil
        log = []
    }

    func songNameEdited() { songNameIsAutomatic = false }

    private func reloadInputs() {
        let inputs = inputs
        let workDirectory = workDirectory
        busyMessage = "Reading files…"
        lastError = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try SunoImporter.load(inputs, workDirectory: workDirectory) }
            }.value
            busyMessage = nil
            switch result {
            case .success(let imported): apply(imported)
            case .failure(let error):
                lastError = "Couldn't read the files: \(error.localizedDescription)"
                append(lastError!)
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
        } else if bpmText.isEmpty {
            bpmText = "120"
        }

        append("Found \(imported.stems.count) audio stem(s) and \(imported.midiParts.count) MIDI part(s).")
        if let mixdown = imported.mixdown { append("Mixdown: \(mixdown.name)") }
        for warning in imported.warnings { append("Note: \(warning)") }
    }

    // MARK: - Project settings

    func chooseSaveFolder() {
        if let folder = Panels.chooseFolder(prompt: "Save Here") { saveFolder = folder }
    }

    func chooseAbletonApp() {
        if let app = Panels.chooseFiles(types: ["app"], allowsMultiple: false).first, let install = AbletonInstall(appURL: app) {
            if !installs.contains(install) { installs.append(install) }
            ableton = install
        }
    }

    // MARK: - Template

    func chooseTemplate() {
        if let url = Panels.chooseFiles(types: ["als"], allowsMultiple: false).first { loadTemplate(url) }
    }

    func loadTemplate(_ url: URL) {
        busyMessage = "Reading \(url.deletingPathExtension().lastPathComponent)…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try LiveTemplate(url: url) }
            }.value
            busyMessage = nil
            switch result {
            case .success(let loaded):
                template = loaded
                soundChoices = [:]
                append("Template: \(loaded.summary)")
            case .failure(let error):
                lastError = "Couldn't read \(url.lastPathComponent): \(error.localizedDescription)"
                append(lastError!)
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

    /// What `.automatic` will pick for a part.
    func automaticSound(for part: MIDIPart) -> String {
        if let template, copyInstruments || copyEffects,
           let match = template.bestMatch(name: part.name, category: part.category, isMIDI: true) {
            return match.soundNames.first ?? match.name
        }
        return presets(for: part.category).first?.deletingPathExtension().lastPathComponent ?? "No instrument"
    }

    /// Short label for the part's current sound, for its menu button.
    func soundLabel(for part: MIDIPart) -> String {
        switch soundChoices[part.id] ?? .automatic {
        case .automatic: automaticSound(for: part)
        case .none: "No instrument"
        case .templateTrack(let id): templateMIDITracks.first { $0.id == id }?.soundNames.first ?? "Template track"
        case .corePreset(let url): url.deletingPathExtension().lastPathComponent
        }
    }

    // MARK: - Build

    func build() {
        guard canBuild else { return }
        var options = BuildOptions(songName: songName, bpm: bpm ?? suno.detectedBPM ?? 120, saveFolder: saveFolder)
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
        busyMessage = "Building “\(songName)”…"
        lastError = nil
        append("")
        append(followsTempoMap
            ? "Building “\(songName)”, following Suno's tempo map…"
            : "Building “\(songName)” at \(Self.format(options.bpm)) BPM…")
        if let warning = saveFolderWarning { append("Note: \(warning)") }

        Task {
            let (result, lines) = await Task.detached(priority: .userInitiated) { () -> (Result<BuildResult, Error>, [String]) in
                var lines: [String] = []
                let result = Result {
                    try FileManager.default.createDirectory(at: options.saveFolder, withIntermediateDirectories: true)
                    return try ProjectBuilder.build(suno, options: options) { lines.append($0) }
                }
                return (result, lines)
            }.value
            busyMessage = nil
            lines.forEach(append)
            switch result {
            case .success(let built):
                lastResult = built
                if openAfter { openInLive() }
                // Ready for another build without clobbering this one.
                if songNameIsAutomatic { songName = ProjectBuilder.uniqueSongName(suno.songName ?? songName, in: saveFolder) }
            case .failure(let error):
                lastError = error.localizedDescription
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

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// `~/Music/Ableton` rather than the full path.
    static func abbreviated(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

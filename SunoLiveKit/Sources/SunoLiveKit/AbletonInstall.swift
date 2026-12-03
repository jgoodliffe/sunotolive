import Foundation

/// An installed copy of Ableton Live, used for its empty default set and Core Library sounds.
public struct AbletonInstall: Identifiable, Hashable, Sendable {
    public let appURL: URL
    public let version: String

    public var id: URL { appURL }
    public var name: String { appURL.deletingPathExtension().lastPathComponent }
    public var displayName: String { "\(name) (\(version))" }

    public var resources: URL { appURL.appendingPathComponent("Contents/App-Resources", isDirectory: true) }
    public var coreLibrary: URL { resources.appendingPathComponent("Core Library", isDirectory: true) }
    public var defaultLiveSet: URL { resources.appendingPathComponent("Builtin/Templates/DefaultLiveSet.als") }

    /// Bundled sets known to contain a group track, used when the base set has none to copy.
    public var groupTrackSources: [URL] {
        [
            "Templates/Podcast & Radio.als",
            "Lessons/Sets/Live 11 Suite Empty.als",
        ].map { coreLibrary.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The sets to build a project from when there's no template: an empty base set, then sets to borrow
    /// track types from that the base doesn't have (MIDI tracks, group tracks).
    ///
    /// Every set shares the Core Library presets' file format. `DefaultLiveSet.als` is older than the
    /// presets that ship beside it (Live 13 still ships a Live 12.1 one), and Live reads a whole set as
    /// the version in its header. A Live 13 rack pasted into a Live 12.1 set gets "upgraded" a second
    /// time on load and its instruments don't work. When the default set doesn't match, the base is
    /// Live's own empty 8-track template instead, which is saved in the presets' format.
    public func buildSets() -> (base: URL, prototypes: [URL]) {
        let candidates = [defaultLiveSet] + [
            "Templates/8-Track Template.als",
            "Templates/Quick Start Beat.als",
            "Templates/Quick Start Song.als",
            "Templates/Podcast & Radio.als",
            "Lessons/Sets/Live 11 Suite Empty.als",
        ].map { coreLibrary.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let format = presetFormat else {
            return (defaultLiveSet, groupTrackSources)
        }
        let matching = candidates.filter { LiveFileFormat.minorVersion(of: $0) == format }
        guard let base = matching.first else {
            return (defaultLiveSet, groupTrackSources)
        }
        return (base, Array(matching.dropFirst()))
    }

    /// The file format of this install's Core Library presets, e.g. "13.0_13013".
    public var presetFormat: String? {
        for category in [InstrumentCategory.piano, .bass, .drums] {
            if let preset = defaultPreset(for: category), let format = LiveFileFormat.minorVersion(of: preset) {
                return format
            }
        }
        return nil
    }

    public init?(appURL: URL) {
        let defaultSet = appURL.appendingPathComponent("Contents/App-Resources/Builtin/Templates/DefaultLiveSet.als")
        guard FileManager.default.fileExists(atPath: defaultSet.path) else { return nil }
        self.appURL = appURL
        let raw = Bundle(url: appURL)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        version = raw.split(separator: " ").first.map(String.init) ?? raw
    }

    /// Every Live install in /Applications and ~/Applications, newest version first.
    public static func installed() -> [AbletonInstall] {
        let folders = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
        var installs: [AbletonInstall] = []
        for folder in folders {
            let apps = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for app in apps where app.pathExtension == "app" && app.lastPathComponent.hasPrefix("Ableton Live") {
                if let install = AbletonInstall(appURL: app) { installs.append(install) }
            }
        }
        return installs.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
    }

    /// Core Library rack presets for a category, in the order they should be tried.
    public func presets(for category: InstrumentCategory) -> [URL] {
        var result: [URL] = []
        for folder in category.coreLibraryRackFolders {
            // Use the first layout that has presets for this folder, so a folder found in both
            // Live 13's current and legacy libraries isn't listed twice.
            for root in Self.rackRoots(for: folder, in: coreLibrary) {
                guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
                let found = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "adg" }
                guard !found.isEmpty else { continue }
                result.append(contentsOf: found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
                break
            }
        }
        return result
    }

    /// Where a rack folder such as "Instrument Racks/Bass" lives, in the order to try.
    ///
    /// - Live 12 and earlier: `Racks/Instrument Racks/Bass`, `Racks/Drum Racks/Acoustic`.
    /// - Live 13: `Presets/Instruments/Racks/Bass`, `Presets/Drum Racks/Acoustic`. Folders Live 13
    ///   retired (such as Winds and Percussive) are still in `Presets/Legacy/Racks/…`.
    static func rackRoots(for folder: String, in coreLibrary: URL) -> [URL] {
        var paths = ["Racks/\(folder)"]
        let parts = folder.split(separator: "/", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            switch parts[0] {
            case "Instrument Racks": paths.append("Presets/Instruments/Racks/\(parts[1])")
            case "Drum Racks": paths.append("Presets/Drum Racks/\(parts[1])")
            case "Audio Effect Racks": paths.append("Presets/Audio Effects/Racks/\(parts[1])")
            case "MIDI Effect Racks": paths.append("Presets/MIDI Effects/Racks/\(parts[1])")
            default: break
            }
        }
        paths.append("Presets/Legacy/Racks/\(folder)")
        return paths.map { coreLibrary.appendingPathComponent($0, isDirectory: true) }
    }

    public func defaultPreset(for category: InstrumentCategory) -> URL? {
        presets(for: category).first
    }
}

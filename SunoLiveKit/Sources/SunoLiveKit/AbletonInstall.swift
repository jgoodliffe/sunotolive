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
            let root = coreLibrary.appendingPathComponent("Racks/\(folder)", isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            let found = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "adg" }
            result.append(contentsOf: found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
        }
        return result
    }

    public func defaultPreset(for category: InstrumentCategory) -> URL? {
        presets(for: category).first
    }
}

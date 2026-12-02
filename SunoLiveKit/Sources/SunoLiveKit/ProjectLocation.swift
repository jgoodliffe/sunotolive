import Foundation

/// Where projects are saved.
public enum ProjectLocation {
    /// `~/Music/Ableton`, where Live keeps its own projects and User Library.
    public static var defaultSaveFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Ableton", isDirectory: true)
    }
}

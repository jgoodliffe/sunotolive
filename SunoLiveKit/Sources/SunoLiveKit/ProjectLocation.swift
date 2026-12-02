import Foundation

/// Where projects are saved, and whether Live will be able to read them there.
public enum ProjectLocation {
    /// `~/Music/Ableton`, where Live keeps its own projects and User Library.
    public static var defaultSaveFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Ableton", isDirectory: true)
    }

    /// The name of the privacy-protected place `folder` is in, or nil if it isn't in one.
    ///
    /// macOS asks before an app reads Desktop, Documents, Downloads, iCloud Drive or a cloud-storage folder
    /// (Dropbox, Google Drive…). Opening a set from Suno to Live gives Live that one `.als` file, but not
    /// the samples beside it, so without "Files and Folders" access Live opens the set with every clip
    /// offline ("The file … could not be opened" in Live's Log.txt).
    public static func protectedFolderName(for folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().path
        let protected: [(String, String)] = [
            ("Desktop", "Desktop"),
            ("Documents", "Documents"),
            ("Downloads", "Downloads"),
            ("Library/Mobile Documents", "iCloud Drive"),
            ("Library/CloudStorage", "cloud storage"),
        ]
        let homePath = home.standardizedFileURL.resolvingSymlinksInPath().path
        for (relative, name) in protected {
            let root = homePath + "/" + relative
            if path == root || path.hasPrefix(root + "/") { return name }
        }
        return nil
    }

}

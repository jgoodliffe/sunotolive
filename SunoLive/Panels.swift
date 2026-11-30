import AppKit
import UniformTypeIdentifiers

/// Thin wrappers around NSOpenPanel.
@MainActor
enum Panels {
    static func chooseFiles(types: [String], allowsMultiple: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = allowsMultiple
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        if types.contains("app") { panel.treatsFilePackagesAsDirectories = false }
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func chooseFolder(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
}

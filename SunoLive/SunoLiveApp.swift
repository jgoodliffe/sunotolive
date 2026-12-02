import SwiftUI

@main
struct SunoLiveApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        Window("Suno to Live", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1040, height: 700)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands { AppCommands(model: model) }

        Window("About Suno to Live", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)

        Window("Suno to Live Help", id: "help") {
            HelpView()
        }
        .defaultSize(width: 640, height: 720)
    }
}

/// Files dropped on the Dock icon, opened with "Open With", or passed to `open -a` go into the drop list.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func application(_ application: NSApplication, open urls: [URL]) {
        model.add(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

private struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Suno to Live") { openWindow(id: "about") }
        }

        CommandGroup(replacing: .newItem) {
            Button("Add Files…", action: model.chooseFiles)
                .keyboardShortcut("o")
            Button("Add Folder…", action: model.chooseFolder)
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Clear All Files", action: model.clearInputs)
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.inputs.isEmpty || model.isBusy)
        }

        CommandMenu("Project") {
            Button("Build Live Set", action: model.build)
                .keyboardShortcut("b")
                .disabled(!model.canBuild)
            Divider()
            Button("Open in Live", action: model.openInLive)
                .keyboardShortcut("l")
                .disabled(model.lastResult == nil)
            Button("Show in Finder", action: model.revealProject)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.lastResult == nil)
            Divider()
            Button("Use Sounds From a Set…", action: model.chooseTemplate)
            Button("Stop Using Set", action: model.clearTemplate)
                .disabled(model.template == nil)
            Divider()
            Button("Choose Save Folder…", action: model.chooseSaveFolder)
        }

        CommandGroup(replacing: .help) {
            Button("Suno to Live Help") { openWindow(id: "help") }
                .keyboardShortcut("?")
            Divider()
            Link("Report an Issue…", destination: AppModel.issuesURL)
            Link("Suno to Live on GitHub", destination: AppModel.repositoryURL)
        }
    }
}

import SwiftUI

@main
struct SunoLiveApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Suno to Ableton", id: "main") {
            ContentView(model: model)
        }
        .windowResizability(.contentMinSize)
    }
}

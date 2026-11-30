import SunoLiveKit
import SwiftUI

/// "Pick sounds per track…": choose where each Suno MIDI part gets its instrument from.
struct SoundPickerView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pick sounds per track").font(.title3.bold())
            Text("Automatic uses the best-matching track from your project, or a Core Library sound for the part's category.")
                .font(.callout).foregroundStyle(.secondary)

            Table(model.suno.midiParts) {
                TableColumn("Suno part") { part in
                    VStack(alignment: .leading) {
                        Text(part.name)
                        Text("\(part.category.displayName) · \(part.notes.count) notes")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .width(min: 160, ideal: 200)

                TableColumn("Sound") { part in
                    SoundMenu(model: model, part: part)
                }
            }
            .frame(minHeight: 320)

            HStack {
                Button("Reset all to Automatic") { model.soundChoices = [:] }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(minWidth: 720, minHeight: 460)
    }
}

private struct SoundMenu: View {
    @Bindable var model: AppModel
    let part: MIDIPart

    private var choice: Binding<SoundChoice> {
        Binding(
            get: { model.soundChoices[part.id] ?? .automatic },
            set: { model.soundChoices[part.id] = $0 == .automatic ? nil : $0 }
        )
    }

    var body: some View {
        Picker("", selection: choice) {
            Text("Automatic — \(model.automaticDescription(for: part))").tag(SoundChoice.automatic)
            Text("No instrument").tag(SoundChoice.none)

            if !model.templateMIDITracks.isEmpty {
                Section("From your project") {
                    ForEach(model.templateMIDITracks) { track in
                        Text("\(track.name) — \(track.soundSummary)").tag(SoundChoice.templateTrack(track.id))
                    }
                }
            }

            let presets = model.presets(for: part.category)
            if !presets.isEmpty {
                Section("Core Library · \(part.category.displayName)") {
                    ForEach(presets, id: \.self) { url in
                        Text(url.deletingPathExtension().lastPathComponent).tag(SoundChoice.corePreset(url))
                    }
                }
            }
        }
        .labelsHidden()
    }
}

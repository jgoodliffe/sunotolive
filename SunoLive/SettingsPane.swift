import SunoLiveKit
import SwiftUI

/// The right-hand sidebar: project, timing, sounds and layout options.
struct SettingsPane: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            projectSection
            timingSection
            soundsSection
            layoutSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Project

    private var projectSection: some View {
        Section("Project") {
            TextField("Name", text: Binding(
                get: { model.songName },
                set: { if $0 != model.songName { model.songName = $0; model.songNameEdited() } }
            ), prompt: Text("Song name"))

            LabeledContent("Save to") {
                Button(action: model.chooseSaveFolder) {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                        Text(AppModel.abbreviated(model.saveFolder))
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .buttonStyle(.borderless)
                .help(model.saveFolder.path)
            }
            if let warning = model.saveFolderWarning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if model.installs.isEmpty && model.ableton == nil {
                LabeledContent("Ableton Live") {
                    Button("Choose…", action: model.chooseAbletonApp)
                }
                Text("Live wasn't found in Applications. Its empty set and Core Library sounds are needed to build.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Picker("Ableton Live", selection: $model.ableton) {
                    ForEach(model.installs) { install in
                        Text("Live \(install.version)").tag(Optional(install))
                    }
                }
            }
        }
    }

    // MARK: Timing

    private var timingSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.suno.tempoMap != nil && model.followTempoMap },
                set: { model.followTempoMap = $0 }
            )) {
                Text("Follow Suno's tempo")
                Text(model.tempoRange.map { "\($0), \(model.tempoChangeCount) changes as tempo automation" }
                     ?? "These files have one steady tempo")
            }
            .disabled(model.suno.tempoMap == nil)

            if !model.followsTempoMap {
                LabeledContent("Tempo") {
                    HStack(spacing: 4) {
                        TextField("Tempo", text: $model.bpmText, prompt: Text("120"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                        Text("BPM").foregroundStyle(.secondary)
                    }
                }
            }

            Toggle(isOn: $model.snapMIDI) {
                Text("Snap MIDI to 1/16")
                Text("Notes already close to the grid move onto it")
            }
        } header: {
            Text("Timing")
        }
    }

    // MARK: Sounds

    private var soundsSection: some View {
        Section("Sounds") {
            if let template = model.template {
                LabeledContent {
                    Button("Remove", role: .destructive, action: model.clearTemplate)
                        .buttonStyle(.borderless)
                } label: {
                    Label {
                        Text(template.title)
                        Text("\(template.tracks.count) tracks · \(template.returnCount) returns")
                    } icon: {
                        Image(systemName: "doc.badge.gearshape")
                    }
                }
                DisclosureGroup("Copy from this set") {
                    Toggle("Instruments and plug-ins", isOn: $model.copyInstruments)
                    Toggle("Track effects", isOn: $model.copyEffects)
                    Toggle("Return tracks and sends", isOn: $model.copyReturns)
                    Toggle("Main track effects", isOn: $model.copyMainEffects)
                    Toggle("Volume and pan", isOn: $model.copyLevels)
                }
            } else {
                LabeledContent {
                    Button("Choose Set…", action: model.chooseTemplate)
                } label: {
                    Text("Use your own set")
                    Text("Copy instruments, effects and returns from one of your .als projects. Otherwise sounds come from Live's Core Library.")
                }
            }
        }
    }

    // MARK: Layout

    private var layoutSection: some View {
        Section("Layout") {
            Toggle("Group Audio and MIDI tracks", isOn: $model.useGroups)
            Toggle("Mute the mixdown", isOn: $model.muteMixdown)
            Toggle("Arm MIDI tracks", isOn: $model.armMIDITracks)
            Toggle("Open in Live after building", isOn: $model.openInLiveWhenDone)
        }
    }
}

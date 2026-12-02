import SunoLiveKit
import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Suno to Ableton")
                .font(.title2.bold())

            inputSection
            settingsSection
            templateSection
            buildBar
            LogView(lines: model.log)
        }
        .padding(18)
        .frame(minWidth: 680, minHeight: 820)
        .sheet(isPresented: $model.isShowingSoundPicker) {
            SoundPickerView(model: model)
        }
    }

    // MARK: 1. Input

    private var inputSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                DropZone(model: model)
                HStack {
                    Text("Drag files or folders onto this box").foregroundStyle(.secondary)
                    Spacer()
                    Button("Add files…") {
                        model.add(Panels.chooseFiles(types: ["zip", "wav", "aif", "aiff", "flac", "mp3", "m4a", "mid", "midi"]))
                    }
                    Button("Add folder…") {
                        if let folder = Panels.chooseFolder(prompt: "Add") { model.add([folder]) }
                    }
                    Button("Clear", action: model.clearInputs)
                        .disabled(model.inputs.isEmpty)
                }
                .font(.callout)
            }
            .padding(4)
        } label: {
            Text("1. Drop your Suno files here (zips, WAVs, MIDI – any mix)")
        }
    }

    // MARK: 2. Settings

    private var settingsSection: some View {
        GroupBox("2. Settings") {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Song name")
                    TextField("", text: Binding(
                        get: { model.songName },
                        set: { model.songName = $0; model.songNameEdited() }
                    ))
                    .gridCellColumns(2)
                }
                GridRow {
                    Text("BPM")
                    TextField("", text: $model.bpmText)
                        .frame(width: 80)
                        .gridColumnAlignment(.leading)
                        .disabled(model.followsTempoMap)
                    Text(model.followsTempoMap ? "follows Suno's tempo map instead" : model.bpmHint)
                        .foregroundStyle(.secondary).font(.callout)
                }
                GridRow(alignment: .top) {
                    Text("Timing")
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $model.followTempoMap) {
                            Text("Follow Suno's tempo map with tempo automation")
                            + Text(model.tempoMapDescription.map { " (\($0))" } ?? " (no tempo changes in these files)")
                                .foregroundStyle(.secondary)
                        }
                        .disabled(model.suno.tempoMap == nil)
                        Toggle("Snap MIDI notes that are close to the 1/16 grid", isOn: $model.snapMIDI)
                    }
                    .gridCellColumns(2)
                }
                GridRow {
                    Text("Save to")
                    Text(model.saveFolder.path)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Browse…") {
                        if let folder = Panels.chooseFolder(prompt: "Save Here") { model.saveFolder = folder }
                    }
                }
                GridRow {
                    Text("Ableton Live")
                    abletonPicker
                    Button("Browse…") {
                        if let app = Panels.chooseFiles(types: ["app"], allowsMultiple: false).first,
                           let install = AbletonInstall(appURL: app) {
                            model.ableton = install
                        }
                    }
                }
            }
            .padding(4)
        }
    }

    @ViewBuilder
    private var abletonPicker: some View {
        if model.installs.isEmpty && model.ableton == nil {
            Text("Not found — choose your Live app (its empty set and Core Library sounds are used)")
                .foregroundStyle(.orange)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Picker("", selection: $model.ableton) {
                    ForEach(model.installs) { install in
                        Text(install.displayName).tag(Optional(install))
                    }
                    if let current = model.ableton, !model.installs.contains(current) {
                        Text(current.displayName).tag(Optional(current))
                    }
                }
                .labelsHidden()
                .fixedSize()
                Text("Instrument sounds are taken from its Core Library")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Template

    private var templateSection: some View {
        GroupBox("Sounds from your own Ableton project (optional)") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Choose project…") {
                        if let url = Panels.chooseFiles(types: ["als"], allowsMultiple: false).first {
                            model.loadTemplate(url)
                        }
                    }
                    Button("Pick sounds per track…") { model.isShowingSoundPicker = true }
                        .disabled(model.suno.midiParts.isEmpty)
                    Button("Clear", action: model.clearTemplate)
                        .disabled(model.template == nil)
                }
                Text(model.templateSummary
                     ?? "Pick one of your own .als projects and its plug-ins (VSTs), instruments, effects, sends and master chain are copied into the new project.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 14) {
                    Toggle("Instruments / VSTs", isOn: $model.copyInstruments)
                    Toggle("Effects on tracks", isOn: $model.copyEffects)
                    Toggle("Sends & return tracks", isOn: $model.copyReturns)
                    Toggle("Master effects", isOn: $model.copyMainEffects)
                    Toggle("Levels (faders, pan)", isOn: $model.copyLevels)
                }
                .disabled(model.template == nil)

                Divider()

                HStack(spacing: 14) {
                    Toggle("Group Audio / MIDI tracks", isOn: $model.useGroups)
                    Toggle("Mute mixdown", isOn: $model.muteMixdown)
                    Toggle("Arm MIDI tracks", isOn: $model.armMIDITracks)
                    Toggle("Open in Live when done", isOn: $model.openInLiveWhenDone)
                }
            }
            .toggleStyle(.checkbox)
            .padding(4)
        }
    }

    // MARK: 3. Build

    private var buildBar: some View {
        HStack {
            Button("3. Build Ableton project", action: model.build)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canBuild)
            Button("Open folder", action: model.revealProject)
                .disabled(model.lastResult == nil)
            Button("Open in Live", action: model.openInLive)
                .disabled(model.lastResult == nil)
            Spacer()
            if model.isBusy {
                ProgressView().controlSize(.small)
            }
        }
    }
}

// MARK: - Drop zone

private struct DropZone: View {
    let model: AppModel
    @State private var isTargeted = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: .textBackgroundColor))
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: model.inputs.isEmpty ? [5] : []))

            if model.inputs.isEmpty {
                Text("Drop Suno zips, stems or MIDI here")
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(model.inputs, id: \.self) { url in
                            Text(url.lastPathComponent)
                        }
                        if !model.suno.isEmpty {
                            DetectedParts(suno: model.suno).padding(.top, 6)
                        }
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
            }
        }
        .frame(height: 150)
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return true
        } isTargeted: { isTargeted = $0 }
    }
}

private struct DetectedParts: View {
    let suno: SunoImport

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !suno.stems.isEmpty {
                Text("Audio: " + suno.stems.map { $0.isMixdown ? "\($0.name) (mix)" : $0.name }.joined(separator: ", "))
            }
            if !suno.midiParts.isEmpty {
                Text("MIDI: " + suno.midiParts.map(\.name).joined(separator: ", "))
            }
        }
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Log

private struct LogView: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line).id(index)
                    }
                }
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.35)))
            .frame(minHeight: 160)
            .onChange(of: lines.count) { _, count in
                proxy.scrollTo(count - 1, anchor: .bottom)
            }
        }
    }
}

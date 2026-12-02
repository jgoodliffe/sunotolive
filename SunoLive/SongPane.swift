import SunoLiveKit
import SwiftUI

/// The left side of the window: a drop target that turns into the song's track list.
struct SongPane: View {
    @Bindable var model: AppModel
    @State private var isTargeted = false

    var body: some View {
        Group {
            if model.suno.isEmpty {
                EmptyDropView(model: model, isTargeted: isTargeted)
            } else {
                TrackListView(model: model)
            }
        }
        .overlay {
            if isTargeted && !model.suno.isEmpty {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return true
        } isTargeted: { isTargeted = $0 }
    }
}

// MARK: - Empty state

private struct EmptyDropView: View {
    let model: AppModel
    let isTargeted: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(isTargeted ? 0.22 : 0.12))
                    .frame(width: 104, height: 104)
                Image(systemName: model.isBusy ? "waveform" : "waveform.badge.plus")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.variableColor.iterative, isActive: model.isBusy)
            }

            VStack(spacing: 6) {
                Text(model.isBusy ? "Reading your files…" : "Drop your Suno export here")
                    .font(.title2.weight(.semibold))
                Text("The full song, its stems and its MIDI. Zips, folders and loose files all work.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }

            HStack(spacing: 10) {
                Button("Choose Files…", action: model.chooseFiles)
                Button("Choose Folder…", action: model.chooseFolder)
            }
            .controlSize(.large)
            .disabled(model.isBusy)

            Button("What should I export from Suno?") { openWindow(id: "help") }
                .buttonStyle(.link)
                .font(.callout)

            Spacer()

            if model.ableton == nil {
                Label("Ableton Live 12 wasn't found. Choose it under Project before building.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.bottom, 8)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                              style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 1.5, dash: isTargeted ? [] : [7, 5]))
                .background(
                    (isTargeted ? Color.accentColor.opacity(0.06) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .padding(16)
        }
        .animation(.snappy(duration: 0.15), value: isTargeted)
    }
}

// MARK: - Track list

private struct TrackListView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            inputBar
            Divider()
            trackList
        }
    }

    private var trackList: some View {
        List {
            Section {
                SongHeader(model: model)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 14, leading: 12, bottom: 6, trailing: 12))
                ForEach(model.suno.warnings.filter { !$0.contains("tempo drifts") }, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .listRowSeparator(.hidden)
                }
            }

            if !model.suno.stems.isEmpty {
                Section {
                    ForEach(model.suno.stems) { stem in
                        AudioRow(stem: stem, muted: stem.isMixdown && model.muteMixdown)
                    }
                } header: {
                    SectionTitle(title: "Audio", detail: "\(model.suno.stems.count) stems", systemImage: "waveform")
                }
            }

            if !model.suno.midiParts.isEmpty {
                Section {
                    ForEach(model.suno.midiParts) { part in
                        MIDIRow(model: model, part: part)
                    }
                } header: {
                    SectionTitle(title: "MIDI", detail: "\(model.suno.midiParts.count) parts", systemImage: "pianokeys")
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    private var inputBar: some View {
        HStack {
            Text(model.inputs.map(\.lastPathComponent).joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(model.inputs.map(\.path).joined(separator: "\n"))
            Spacer()
            Button("Add Files…", systemImage: "plus", action: model.chooseFiles)
            Button("Clear", systemImage: "xmark", action: model.clearInputs)
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .disabled(model.isBusy)
    }
}

private struct SongHeader: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.songName.isEmpty ? (model.suno.songName ?? "Untitled") : model.songName)
                .font(.system(size: 26, weight: .bold))
                .lineLimit(1)
            HStack(spacing: 6) {
                if model.followsTempoMap, let range = model.tempoRange {
                    Chip(text: range, systemImage: "metronome")
                        .help("Follows Suno's tempo map: \(model.tempoChangeCount) tempo changes")
                } else if let bpm = model.bpm {
                    Chip(text: "\(AppModel.format(bpm)) BPM", systemImage: "metronome")
                }
                let signature = model.suno.timeSignature ?? .fourFour
                Chip(text: "\(signature.numerator)/\(signature.denominator)", systemImage: nil)
                if model.songLength > 0 {
                    Chip(text: AppModel.duration(model.songLength), systemImage: "clock")
                }
                Chip(text: "\(model.trackCount) tracks", systemImage: "square.stack.3d.up")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Chip: View {
    let text: String
    let systemImage: String?

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text).monospacedDigit()
        }
        .font(.callout)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }
}

private struct SectionTitle: View {
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title).fontWeight(.semibold)
            Text(detail).foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .padding(.top, 8)
    }
}

private struct AudioRow: View {
    let stem: AudioStem
    let muted: Bool

    var body: some View {
        HStack(spacing: 10) {
            ColorSwatch(index: stem.isMixdown ? ProjectBuilder.mixdownColor : stem.category.liveColorIndex)
            Text(stem.name).lineLimit(1)
            if stem.isMixdown {
                Badge(text: muted ? "Mixdown · muted" : "Mixdown")
            }
            Spacer()
            Text(stem.isMixdown ? "Full song" : stem.category.displayName)
                .foregroundStyle(.secondary)
            Text(AppModel.duration(stem.durationSeconds))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }
}

private struct MIDIRow: View {
    @Bindable var model: AppModel
    let part: MIDIPart

    var body: some View {
        HStack(spacing: 10) {
            ColorSwatch(index: part.category.liveColorIndex)
            VStack(alignment: .leading, spacing: 1) {
                Text(part.name).lineLimit(1)
                Text("\(part.notes.count) notes · \(part.category.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            SoundMenu(model: model, part: part)
        }
        .padding(.vertical, 2)
    }
}

private struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.15), in: Capsule())
            .foregroundStyle(Color.accentColor)
    }
}

/// Where a MIDI part's instrument comes from: automatic, none, a track in the user's set, or a Core Library preset.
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
        Menu {
            Picker("Sound", selection: choice) {
                Text("Automatic (\(model.automaticSound(for: part)))").tag(SoundChoice.automatic)
                Text("No Instrument").tag(SoundChoice.none)
            }
            .pickerStyle(.inline)

            if !model.templateMIDITracks.isEmpty {
                Picker("From \(model.template?.title ?? "your set")", selection: choice) {
                    ForEach(model.templateMIDITracks) { track in
                        Text("\(track.name) — \(track.soundSummary)").tag(SoundChoice.templateTrack(track.id))
                    }
                }
                .pickerStyle(.inline)
            }

            let presets = model.presets(for: part.category)
            if !presets.isEmpty {
                Picker("Core Library · \(part.category.displayName)", selection: choice) {
                    ForEach(presets, id: \.self) { url in
                        Text(url.deletingPathExtension().lastPathComponent).tag(SoundChoice.corePreset(url))
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            HStack(spacing: 4) {
                if model.soundChoices[part.id] == nil {
                    Image(systemName: "wand.and.stars").imageScale(.small).foregroundStyle(.secondary)
                }
                Text(model.soundLabel(for: part)).lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Choose this part's instrument")
    }
}

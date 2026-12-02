import SunoLiveKit
import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var showsLog = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 0) {
            SongPane(model: model)
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            SettingsPane(model: model)
                .frame(width: 330)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if showsLog {
                    Divider()
                    LogView(lines: model.log)
                        .frame(height: 170)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                Divider()
                FooterBar(model: model, showsLog: $showsLog)
            }
            .background(.bar)
        }
        .frame(minWidth: 900, minHeight: 600)
        .navigationTitle("Suno to Live")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { openWindow(id: "help") } label: {
                    Label("Help", systemImage: "questionmark.circle")
                }
                .help("Suno to Live Help")
            }
        }
        .animation(.snappy(duration: 0.2), value: showsLog)
    }
}

// MARK: - Footer

private struct FooterBar: View {
    @Bindable var model: AppModel
    @Binding var showsLog: Bool

    var body: some View {
        HStack(spacing: 12) {
            status
            Spacer(minLength: 12)

            Button { showsLog.toggle() } label: {
                Label("Log", systemImage: "text.alignleft")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .foregroundStyle(showsLog ? Color.accentColor : .secondary)
            .help(showsLog ? "Hide the build log" : "Show the build log")
            .disabled(model.log.isEmpty)

            if model.lastResult != nil, !model.isBusy {
                Button("Show in Finder", action: model.revealProject)
                Button("Open in Live", action: model.openInLive)
                    .buttonStyle(.borderedProminent)
            } else {
                Button(action: model.build) {
                    Text("Build Live Set").frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canBuild)
                .help(model.buildBlocker ?? "Write the Ableton Live project (⌘B)")
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var status: some View {
        if let message = model.busyMessage {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).foregroundStyle(.secondary)
            }
        } else if let error = model.lastError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(2)
        } else if let result = model.lastResult {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Built ") + Text(result.setURL.lastPathComponent).bold()
                Button("Build Again", action: model.build)
                    .buttonStyle(.link)
                    .controlSize(.regular)
                    .disabled(!model.canBuild)
            }
        } else if let blocker = model.buildBlocker {
            Text(blocker).foregroundStyle(.secondary)
        } else {
            Text("Ready to build \(model.trackCount) tracks").foregroundStyle(.secondary)
        }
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
                        Text(line.isEmpty ? " " : line)
                            .foregroundStyle(line.hasPrefix("Build failed") ? .red : line.hasPrefix("Note:") ? .orange : .primary)
                            .id(index)
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
            .onChange(of: lines.count) { _, count in
                proxy.scrollTo(count - 1, anchor: .bottom)
            }
        }
    }
}

import SwiftUI

struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header

                HelpSection(title: "Quick start", systemImage: "bolt.fill") {
                    Step(number: 1, title: "Export from Suno",
                         text: "Download the song as a WAV, plus its stems and its MIDI. You'll get a WAV file and one or two zips or folders.")
                    Step(number: 2, title: "Drop everything in",
                         text: "Drag the WAV, zips and folders onto the window in one go. Suno to Live works out which file is the full mix, which are stems and which are MIDI, and reads the tempo.")
                    Step(number: 3, title: "Check the settings",
                         text: "The name, tempo and sounds are filled in for you. Change anything in the sidebar, or pick a different instrument for a MIDI part from its menu.")
                    Step(number: 4, title: "Build",
                         text: "Click Build Live Set (⌘B). A project folder with the samples and a .als file is written to your save folder. Click Open in Live.")
                }

                HelpSection(title: "What you get in Live", systemImage: "square.stack.3d.up.fill") {
                    Bullet("An **Audio** group with the full mix (muted, for reference) and every stem.")
                    Bullet("A **MIDI** group with one track per stem, each with an instrument loaded.")
                    Bullet("Every clip starts at bar 1, in the same colours you see in this window.")
                    Bullet("Samples are copied into the project's **Samples/Imported** folder, so the project is self-contained.")
                }

                HelpSection(title: "Timing", systemImage: "metronome.fill") {
                    Bullet("**Follow Suno's tempo.** Suno's tempo drifts slightly through a song. With this on, the drift becomes tempo automation, so Live's grid follows the music and the MIDI lines up with bars and beats. The audio still plays at its original speed.")
                    Bullet("**Steady tempo.** Turn it off to use one tempo for the whole song. The MIDI stays in time with the audio but won't sit exactly on Live's grid.")
                    Bullet("**Snap MIDI to 1/16.** Notes that are already close to a 1/16 line are moved onto it. Triplets, swing and other off-grid notes are left alone.")
                }

                HelpSection(title: "Sounds", systemImage: "pianokeys") {
                    Bullet("By default each MIDI part gets an instrument from Live's Core Library that suits it: a drum kit for drums, a bass for bass, and so on.")
                    Bullet("**Use your own set** to copy instruments, plug-ins, effects, return tracks and the main track's effects from one of your .als projects. Each part is matched to the most similar track in that set.")
                    Bullet("To choose an instrument yourself, click the sound name on a MIDI row.")
                }

                HelpSection(title: "Troubleshooting", systemImage: "wrench.and.screwdriver.fill") {
                    Problem(question: "“Ableton Live wasn't found”",
                            answer: "Suno to Live needs Live 12 installed. If it's somewhere other than Applications, choose it under Project → Ableton Live.")
                    Problem(question: "“… already exists”",
                            answer: "There's already a project with that name in your save folder. Change the name under Project.")
                    Problem(question: "Stems or MIDI are missing",
                            answer: "Open the log (the button next to Build) to see which files were found. Files are matched by name, so keep Suno's original file names.")
                    Problem(question: "The MIDI sounds out of time",
                            answer: "Try turning off Follow Suno's tempo, or Snap MIDI to 1/16, and build again.")
                    Problem(question: "Live says files are missing",
                            answer: "Keep the project folder together. The .als file looks for its samples in the Samples folder next to it.")
                }

                HelpSection(title: "Keyboard shortcuts", systemImage: "command") {
                    Shortcut(keys: "⌘O", action: "Add files")
                    Shortcut(keys: "⇧⌘O", action: "Add a folder")
                    Shortcut(keys: "⌘B", action: "Build Live set")
                    Shortcut(keys: "⌘L", action: "Open the last build in Live")
                    Shortcut(keys: "⇧⌘R", action: "Show the last build in Finder")
                    Shortcut(keys: "⌘⌫", action: "Clear all files")
                }

                HStack(spacing: 14) {
                    Link("Report an Issue", destination: AppModel.issuesURL)
                    Link("Suno to Live on GitHub", destination: AppModel.repositoryURL)
                }
                .font(.callout)
            }
            .padding(32)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 520, minHeight: 480)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text("Suno to Live Help").font(.system(size: 24, weight: .bold))
                Text("From a Suno song to an Ableton Live set in a few seconds.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct HelpSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 10) { content }
        }
    }
}

private struct Step: View {
    let number: Int
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.callout.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.accentColor, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct Bullet: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(.secondary).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Problem: View {
    let question: String
    let answer: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(question).fontWeight(.semibold)
            Text(answer).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Shortcut: View {
    let keys: String
    let action: String

    var body: some View {
        HStack(spacing: 12) {
            Text(keys)
                .font(.system(.callout, design: .rounded).weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .frame(width: 64, alignment: .leading)
            Text(action)
        }
    }
}

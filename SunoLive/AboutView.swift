import SwiftUI

struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .padding(.top, 8)

            VStack(spacing: 4) {
                Text("Suno to Live")
                    .font(.system(size: 22, weight: .bold))
                Text(version)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Text("Turns a Suno export into an Ableton Live set: stems, mixdown and MIDI on tracks, at the song's tempo, ready to play.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300)

            HStack(spacing: 12) {
                Link("GitHub", destination: AppModel.repositoryURL)
                Text("·").foregroundStyle(.tertiary)
                Link("Report an Issue", destination: AppModel.issuesURL)
            }
            .font(.callout)

            Divider().padding(.horizontal, 24)

            Text("Made for Ableton Live 12.\nNot affiliated with Suno, Inc. or Ableton AG.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(width: 380)
    }
}

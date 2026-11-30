import Foundation

/// Reads device chains on tracks: which part is the "sound" (MIDI effects + instrument) and which are effects.
public enum LiveDevices {
    static let friendlyNames: [String: String] = [
        "MidiPitcher": "Midi Pitcher",
        "MidiArpeggiator": "Arpeggiator",
        "MidiChord": "Chord",
        "MidiNoteLength": "Note Length",
        "MidiRandom": "Random",
        "MidiScale": "Scale",
        "MidiVelocity": "Velocity",
        "MxDeviceMidiEffect": "Max MIDI Effect",
        "MxDeviceAudioEffect": "Max Audio Effect",
        "MxDeviceInstrument": "Max Instrument",
        "InstrumentGroupDevice": "Instrument Rack",
        "DrumGroupDevice": "Drum Rack",
        "AudioEffectGroupDevice": "Audio Effect Rack",
        "MidiEffectGroupDevice": "MIDI Effect Rack",
        "OriginalSimpler": "Simpler",
        "MultiSampler": "Sampler",
        "InstrumentVector": "Wavetable",
        "InstrumentImpulse": "Impulse",
        "UltraAnalog": "Analog",
        "LoungeLizard": "Electric",
        "StringStudio": "Tension",
        "Collision": "Collision",
        "Eq8": "EQ Eight",
        "Compressor2": "Compressor",
        "GlueCompressor": "Glue Compressor",
        "AutoFilter2": "Auto Filter",
        "StereoGain": "Utility",
    ]

    public static func devices(on track: XMLElement) -> [XMLElement] {
        track.at("DeviceChain/DeviceChain/Devices")?.childElements() ?? []
    }

    public static func displayName(_ device: XMLElement) -> String {
        if let user = device.firstChild("UserName")?.liveValue, !user.isEmpty { return user }
        if device.name == "PluginDevice", let info = device.firstChild("PluginDesc")?.childElements().first {
            for key in ["PlugName", "Name"] {
                if let name = info.firstChild(key)?.liveValue, !name.isEmpty { return name }
            }
        }
        let tag = device.name ?? "Device"
        if let friendly = friendlyNames[tag] { return friendly }
        return tag.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
    }

    public static func isMIDIEffect(_ device: XMLElement) -> Bool {
        let tag = device.name ?? ""
        return tag.hasPrefix("Midi") || tag == "MxDeviceMidiEffect"
    }

    /// On a MIDI track: everything up to and including the first instrument is the sound; the rest are effects.
    /// On an audio track every device is an effect.
    public static func split(_ devices: [XMLElement], isMIDITrack: Bool) -> (sound: [XMLElement], effects: [XMLElement]) {
        guard isMIDITrack else { return ([], devices) }
        var index = 0
        while index < devices.count, isMIDIEffect(devices[index]) { index += 1 }
        guard index < devices.count else { return (devices, []) }
        return (Array(devices[...index]), Array(devices[(index + 1)...]))
    }
}

public struct TemplateTrack: Identifiable, Hashable, Sendable {
    /// Position among the template's audio/MIDI tracks.
    public let id: Int
    public let name: String
    public let isMIDI: Bool
    public let soundNames: [String]
    public let effectNames: [String]
    public let volume: Double?
    public let pan: Double?
    public let category: InstrumentCategory

    public var soundSummary: String {
        soundNames.isEmpty ? (isMIDI ? "no instrument" : "audio") : soundNames.joined(separator: ", ")
    }
}

/// One of the user's own Live sets, used as a source of instruments, effects, returns and master chain.
public final class LiveTemplate {
    public let url: URL
    public let set: LiveSet
    public let tracks: [TemplateTrack]
    public let returnCount: Int
    public let mainDeviceCount: Int
    private let trackElements: [XMLElement]

    public init(url: URL) throws {
        self.url = url
        set = try LiveSet(url: url)
        trackElements = set.tracks.filter { $0.name == "MidiTrack" || $0.name == "AudioTrack" }
        tracks = trackElements.enumerated().map { index, element in
            let isMIDI = element.name == "MidiTrack"
            let parts = LiveDevices.split(LiveDevices.devices(on: element), isMIDITrack: isMIDI)
            let name = LiveSet.trackName(element)
            let soundNames = parts.sound.map(LiveDevices.displayName)
            return TemplateTrack(
                id: index,
                name: name,
                isMIDI: isMIDI,
                soundNames: soundNames,
                effectNames: parts.effects.map(LiveDevices.displayName),
                volume: element.at("DeviceChain/Mixer/Volume/Manual")?.liveValue.flatMap(Double.init),
                pan: element.at("DeviceChain/Mixer/Pan/Manual")?.liveValue.flatMap(Double.init),
                category: InstrumentCategory.classify(([name] + soundNames).joined(separator: " "))
            )
        }
        returnCount = set.returnTracks.count
        mainDeviceCount = set.mainTrack.map { LiveDevices.devices(on: $0).count } ?? 0
    }

    public var title: String { url.deletingPathExtension().lastPathComponent }

    /// e.g. `Template "Everytime You Lie" (Ableton Live 13.0b25): 15 tracks, 2 returns, 4 master device(s)`
    public var summary: String {
        "Template \"\(title)\" (\(set.creator)): \(set.regularTracks.count) tracks, "
            + "\(returnCount) returns, \(mainDeviceCount) master device(s)"
    }

    public func element(for track: TemplateTrack) -> XMLElement { trackElements[track.id] }

    public func devices(for track: TemplateTrack) -> (sound: [XMLElement], effects: [XMLElement]) {
        LiveDevices.split(LiveDevices.devices(on: element(for: track)), isMIDITrack: track.isMIDI)
    }

    /// Picks the template track whose name/sound best fits a Suno part. Returns nil when nothing fits.
    public func bestMatch(name: String, category: InstrumentCategory, isMIDI: Bool) -> TemplateTrack? {
        let ignored: Set<String> = ["midi", "audio", "track", "the", "and", "section"]
        func tokens(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(ignored)
        }
        let partTokens = tokens(name)
        var best: (track: TemplateTrack, score: Int)?
        for track in tracks where track.isMIDI == isMIDI && !(track.soundNames.isEmpty && track.effectNames.isEmpty) {
            var score = 0
            if track.name.lowercased() == name.lowercased() { score += 100 }
            score += 20 * partTokens.intersection(tokens(track.name)).count
            if category != .other, track.category == category { score += 30 }
            if score > (best?.score ?? 0) { best = (track, score) }
        }
        return best?.track
    }
}

// Templates are read-only after loading, so they can be handed between the UI and background work.
extension LiveTemplate: @unchecked Sendable {}

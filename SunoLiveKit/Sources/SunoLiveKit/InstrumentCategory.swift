import Foundation

/// Broad instrument family used for colouring tracks, ordering them and picking default sounds.
public enum InstrumentCategory: String, CaseIterable, Sendable, Codable {
    case vocals, backingVocals, drums, percussion, bass, piano, keys, guitar
    case strings, brass, woodwinds, pad, lead, synth, fx, other

    public var displayName: String {
        switch self {
        case .vocals: "Vocals"
        case .backingVocals: "Backing Vocals"
        case .drums: "Drums"
        case .percussion: "Percussion"
        case .bass: "Bass"
        case .piano: "Piano"
        case .keys: "Keys"
        case .guitar: "Guitar"
        case .strings: "Strings"
        case .brass: "Brass"
        case .woodwinds: "Woodwinds"
        case .pad: "Pad"
        case .lead: "Lead"
        case .synth: "Synth"
        case .fx: "FX"
        case .other: "Other"
        }
    }

    /// Index into Live's 70-colour clip/track palette.
    public var liveColorIndex: Int {
        switch self {
        case .vocals: 12
        case .backingVocals: 11
        case .drums: 14
        case .percussion: 15
        case .bass: 9
        case .piano: 2
        case .keys: 16
        case .guitar: 1
        case .strings: 21
        case .brass: 7
        case .woodwinds: 5
        case .pad: 24
        case .lead: 17
        case .synth: 3
        case .fx: 10
        case .other: 13
        }
    }

    /// Order used when laying tracks out in the set.
    public var sortOrder: Int { Self.allCases.firstIndex(of: self) ?? 99 }

    /// Folders under `Core Library/Racks` searched (in order) for a default sound.
    public var coreLibraryRackFolders: [String] {
        switch self {
        case .vocals: ["Instrument Racks/Synth Lead", "Instrument Racks/Winds"]
        case .backingVocals: ["Instrument Racks/Pad", "Instrument Racks/Synth Lead"]
        case .drums: ["Drum Racks/Drum Machines", "Drum Racks/Electronic", "Drum Racks/Acoustic"]
        case .percussion: ["Instrument Racks/Percussive", "Drum Racks/Electronic"]
        case .bass: ["Instrument Racks/Bass"]
        case .piano: ["Instrument Racks/Piano & Keys"]
        case .keys: ["Instrument Racks/Piano & Keys", "Instrument Racks/Synth Keys"]
        case .guitar: ["Instrument Racks/Guitar", "Instrument Racks/Plucked"]
        case .strings: ["Instrument Racks/Strings"]
        case .brass: ["Instrument Racks/Brass"]
        case .woodwinds: ["Instrument Racks/Winds"]
        case .pad: ["Instrument Racks/Pad", "Instrument Racks/Evolving"]
        case .lead: ["Instrument Racks/Synth Lead"]
        case .synth: ["Instrument Racks/Synth Keys", "Instrument Racks/Synth Rhythmic"]
        case .fx: ["Instrument Racks/Effects"]
        case .other: ["Instrument Racks/Synth Keys"]
        }
    }

    /// Guess a category from a stem/part/track name, optionally helped by MIDI drum-channel use and GM program.
    public static func classify(_ name: String, isDrumChannel: Bool = false, gmProgram: Int? = nil) -> InstrumentCategory {
        let text = " " + name.lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ") + " "

        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }

        if isDrumChannel { return .drums }
        if has("backing", "bgv", "choir", "harmony", "harmonies", "chorus vox") { return .backingVocals }
        if has("vocal", "vox", "voice", "singer", "lyric") { return .vocals }
        if has("drum", " kit", "beat") { return .drums }
        if has("perc", "shaker", "tamb", "conga", "bongo", "clap", "cowbell") { return .percussion }
        if has("bassoon", "woodwind", "flute", "clarinet", "sax", "oboe", "piccolo", " winds") { return .woodwinds }
        if has("bass", "808", "sub ") { return .bass }
        if has(" pad", "pad ") { return .pad }
        if has("piano", "grand", "rhodes", "e.piano", "epiano", "wurli") { return .piano }
        if has("organ", "keys", "keyboard", "clav", "celesta", "mallet", "marimba", "vibraphone", "bell") { return .keys }
        if has("guitar", "gtr", "banjo", "ukulele", "mandolin", "harp", "pluck") { return .guitar }
        if has("string", "violin", "viola", "cello", "orchestra", "ensemble") { return .strings }
        if has("brass", "trumpet", "horn", "trombone", "tuba") { return .brass }
        if has(" lead") { return .lead }
        if has("synth", "arp") { return .synth }
        if has(" fx", "sfx", "effect", "riser", "noise", "atmos", "sweep", "impact") { return .fx }
        if let program = gmProgram { return fromGMProgram(program) }
        return .other
    }

    public static func fromGMProgram(_ program: Int) -> InstrumentCategory {
        switch program {
        case 0...7: .piano
        case 8...23: .keys
        case 24...31: .guitar
        case 32...39: .bass
        case 40...55: .strings
        case 56...63: .brass
        case 64...79: .woodwinds
        case 80...87: .lead
        case 88...95: .pad
        case 96...103: .fx
        case 112...119: .percussion
        case 120...127: .fx
        default: .other
        }
    }
}

public enum GeneralMIDI {
    public static func programName(_ program: Int) -> String? {
        programNames.indices.contains(program) ? programNames[program] : nil
    }

    public static let programNames: [String] = [
        "Acoustic Grand Piano", "Bright Acoustic Piano", "Electric Grand Piano", "Honky-tonk Piano",
        "Electric Piano 1", "Electric Piano 2", "Harpsichord", "Clavinet",
        "Celesta", "Glockenspiel", "Music Box", "Vibraphone", "Marimba", "Xylophone", "Tubular Bells", "Dulcimer",
        "Drawbar Organ", "Percussive Organ", "Rock Organ", "Church Organ", "Reed Organ", "Accordion", "Harmonica", "Tango Accordion",
        "Acoustic Guitar (nylon)", "Acoustic Guitar (steel)", "Electric Guitar (jazz)", "Electric Guitar (clean)",
        "Electric Guitar (muted)", "Overdriven Guitar", "Distortion Guitar", "Guitar Harmonics",
        "Acoustic Bass", "Electric Bass (finger)", "Electric Bass (pick)", "Fretless Bass",
        "Slap Bass 1", "Slap Bass 2", "Synth Bass 1", "Synth Bass 2",
        "Violin", "Viola", "Cello", "Contrabass", "Tremolo Strings", "Pizzicato Strings", "Orchestral Harp", "Timpani",
        "String Ensemble 1", "String Ensemble 2", "Synth Strings 1", "Synth Strings 2",
        "Choir Aahs", "Voice Oohs", "Synth Voice", "Orchestra Hit",
        "Trumpet", "Trombone", "Tuba", "Muted Trumpet", "French Horn", "Brass Section", "Synth Brass 1", "Synth Brass 2",
        "Soprano Sax", "Alto Sax", "Tenor Sax", "Baritone Sax", "Oboe", "English Horn", "Bassoon", "Clarinet",
        "Piccolo", "Flute", "Recorder", "Pan Flute", "Blown Bottle", "Shakuhachi", "Whistle", "Ocarina",
        "Lead 1 (square)", "Lead 2 (sawtooth)", "Lead 3 (calliope)", "Lead 4 (chiff)",
        "Lead 5 (charang)", "Lead 6 (voice)", "Lead 7 (fifths)", "Lead 8 (bass + lead)",
        "Pad 1 (new age)", "Pad 2 (warm)", "Pad 3 (polysynth)", "Pad 4 (choir)",
        "Pad 5 (bowed)", "Pad 6 (metallic)", "Pad 7 (halo)", "Pad 8 (sweep)",
        "FX 1 (rain)", "FX 2 (soundtrack)", "FX 3 (crystal)", "FX 4 (atmosphere)",
        "FX 5 (brightness)", "FX 6 (goblins)", "FX 7 (echoes)", "FX 8 (sci-fi)",
        "Sitar", "Banjo", "Shamisen", "Koto", "Kalimba", "Bagpipe", "Fiddle", "Shanai",
        "Tinkle Bell", "Agogo", "Steel Drums", "Woodblock", "Taiko Drum", "Melodic Tom", "Synth Drum", "Reverse Cymbal",
        "Guitar Fret Noise", "Breath Noise", "Seashore", "Bird Tweet", "Telephone Ring", "Helicopter", "Applause", "Gunshot",
    ]
}

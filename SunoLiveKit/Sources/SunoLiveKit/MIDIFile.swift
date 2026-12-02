import Foundation

public struct MIDINote: Equatable, Sendable {
    public var key: Int
    public var velocity: Int
    /// Start position in quarter-note beats (Ableton's unit).
    public var startBeat: Double
    public var durationBeats: Double
    public var channel: Int

    public init(key: Int, velocity: Int, startBeat: Double, durationBeats: Double, channel: Int = 0) {
        self.key = key
        self.velocity = velocity
        self.startBeat = startBeat
        self.durationBeats = durationBeats
        self.channel = channel
    }

    public var endBeat: Double { startBeat + durationBeats }
}

public struct TimeSignature: Equatable, Sendable {
    public var numerator: Int
    public var denominator: Int

    public init(_ numerator: Int, _ denominator: Int) {
        self.numerator = numerator
        self.denominator = denominator
    }

    public static let fourFour = TimeSignature(4, 4)

    public var beatsPerBar: Double { Double(numerator) * 4.0 / Double(denominator) }

    /// Ableton's enum encoding for the main track's time signature parameter: (n - 1) + 99 * log2(d).
    public var abletonEnumValue: Int {
        let power = max(0, Int(log2(Double(denominator)).rounded()))
        return (numerator - 1) + 99 * power
    }
}

public struct MIDITrackData: Sendable {
    public var name: String?
    public var instrumentName: String?
    public var program: Int?
    public var notes: [MIDINote]

    public var channels: Set<Int> { Set(notes.map(\.channel)) }
    /// General MIDI channel 10 (index 9) is the drum channel.
    public var usesDrumChannel: Bool { !notes.isEmpty && notes.allSatisfy { $0.channel == 9 } }
}

public struct MIDITempoEvent: Equatable, Sendable {
    public var beat: Double
    public var bpm: Double
}

/// Converts between a MIDI file's beat positions and real time, following every tempo change.
public struct TempoMap: Equatable, Sendable {
    /// Sorted by beat; the first entry is always at beat 0.
    public private(set) var events: [MIDITempoEvent]

    public init(_ events: [MIDITempoEvent]) {
        var sorted = events.sorted { $0.beat < $1.beat }
        if sorted.first.map({ $0.beat > 0 }) ?? true {
            sorted.insert(MIDITempoEvent(beat: 0, bpm: sorted.first?.bpm ?? 120), at: 0)
        }
        self.events = sorted
    }

    public static func constant(_ bpm: Double) -> TempoMap { TempoMap([MIDITempoEvent(beat: 0, bpm: bpm)]) }

    public var isConstant: Bool { Set(events.map { ($0.bpm * 100).rounded() }).count <= 1 }
    public var bpmRange: ClosedRange<Double> { events.map(\.bpm).min()!...events.map(\.bpm).max()! }

    public func seconds(atBeat beat: Double) -> Double {
        var seconds = 0.0
        for (index, event) in events.enumerated() {
            let segmentEnd = index + 1 < events.count ? min(events[index + 1].beat, beat) : beat
            guard segmentEnd > event.beat else { break }
            seconds += (segmentEnd - event.beat) * 60 / event.bpm
        }
        return seconds
    }

    /// Inverse of `seconds(atBeat:)`. Past the last change, the last tempo carries on.
    public func beat(atSeconds target: Double) -> Double {
        var elapsed = 0.0
        for (index, event) in events.enumerated() {
            let secondsPerBeat = 60 / event.bpm
            if index + 1 < events.count {
                let segment = (events[index + 1].beat - event.beat) * secondsPerBeat
                if target < elapsed + segment { return event.beat + (target - elapsed) / secondsPerBeat }
                elapsed += segment
            } else {
                return event.beat + (target - elapsed) / secondsPerBeat
            }
        }
        return 0
    }

    /// Tempo changes only: consecutive events with the same tempo are dropped.
    public var changes: [MIDITempoEvent] {
        var result: [MIDITempoEvent] = []
        for event in events where result.last.map({ abs($0.bpm - event.bpm) > 1e-9 }) ?? true {
            result.append(event)
        }
        return result
    }

    /// The single tempo that covers `beats` beats in the same time as this map does.
    public func averageBPM(over beats: Double) -> Double {
        let time = seconds(atBeat: beats)
        return time > 0 ? beats / time * 60 : events[0].bpm
    }
}

public enum MIDIParseError: Error, LocalizedError {
    case notMIDI
    case truncated
    case smpteTimingUnsupported
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .notMIDI: "Not a standard MIDI file."
        case .truncated: "MIDI file is truncated."
        case .smpteTimingUnsupported: "SMPTE-timed MIDI files are not supported."
        case .malformed(let detail): "Malformed MIDI file: \(detail)"
        }
    }
}

/// A small Standard MIDI File (format 0/1) reader producing beat-based notes.
public struct MIDIFile: Sendable {
    public var format: Int
    public var ticksPerQuarter: Int
    public var tracks: [MIDITrackData]
    public var tempos: [MIDITempoEvent]
    public var timeSignature: TimeSignature?

    public var initialBPM: Double? {
        tempos.min { $0.beat < $1.beat }?.bpm
    }

    public var hasTempoChanges: Bool { !tempoMap.isConstant }

    /// MIDI's default is 120 BPM when a file has no tempo events.
    public var tempoMap: TempoMap { tempos.isEmpty ? .constant(120) : TempoMap(tempos) }

    /// Last beat that carries anything: a note end or a tempo change.
    public var lastBeat: Double {
        max(tracks.flatMap(\.notes).map(\.endBeat).max() ?? 0, tempos.map(\.beat).max() ?? 0)
    }

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public init(data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 14, Array(bytes[0..<4]) == Array("MThd".utf8) else {
            throw MIDIParseError.notMIDI
        }
        var reader = ByteReader(bytes: bytes, position: 4, end: bytes.count)
        let headerLength = try reader.uint32()
        format = try reader.uint16()
        _ = try reader.uint16() // declared track count; we trust the chunks instead
        let division = try reader.uint16()
        guard division & 0x8000 == 0 else { throw MIDIParseError.smpteTimingUnsupported }
        guard division > 0 else { throw MIDIParseError.malformed("division is zero") }
        ticksPerQuarter = division

        var position = 8 + headerLength
        var parsedTracks: [MIDITrackData] = []
        var tempoEvents: [MIDITempoEvent] = []
        var signature: TimeSignature?

        while position + 8 <= bytes.count {
            let chunkID = Array(bytes[position..<(position + 4)])
            var lengthReader = ByteReader(bytes: bytes, position: position + 4, end: bytes.count)
            let length = try lengthReader.uint32()
            let start = position + 8
            let end = min(start + length, bytes.count)
            if chunkID == Array("MTrk".utf8) {
                let track = try Self.parseTrack(
                    bytes: bytes, start: start, end: end, ticksPerQuarter: division,
                    tempos: &tempoEvents, timeSignature: &signature
                )
                parsedTracks.append(track)
            }
            position = start + length
        }

        tracks = parsedTracks
        tempos = tempoEvents
        timeSignature = signature
    }

    private static func parseTrack(
        bytes: [UInt8], start: Int, end: Int, ticksPerQuarter: Int,
        tempos: inout [MIDITempoEvent], timeSignature: inout TimeSignature?
    ) throws -> MIDITrackData {
        var reader = ByteReader(bytes: bytes, position: start, end: end)
        var tick = 0
        var runningStatus: UInt8?
        var openNotes: [Int: [(tick: Int, velocity: Int)]] = [:]
        var notes: [MIDINote] = []
        var name: String?
        var instrument: String?
        var program: Int?
        let tpq = Double(ticksPerQuarter)

        func closeNote(channel: Int, key: Int, at endTick: Int) {
            let slot = channel << 8 | key
            guard var stack = openNotes[slot], !stack.isEmpty else { return }
            let opened = stack.removeFirst()
            openNotes[slot] = stack
            let length = max(1, endTick - opened.tick)
            notes.append(MIDINote(
                key: key, velocity: opened.velocity,
                startBeat: Double(opened.tick) / tpq,
                durationBeats: Double(length) / tpq,
                channel: channel
            ))
        }

        parsing: while reader.position < end {
            tick += try reader.variableLength()
            var status = try reader.uint8()
            if status < 0x80 {
                guard let running = runningStatus else {
                    throw MIDIParseError.malformed("data byte without running status")
                }
                status = running
                reader.position -= 1
            }

            switch status {
            case 0xFF:
                let type = try reader.uint8()
                let length = try reader.variableLength()
                let payload = try reader.take(length)
                runningStatus = nil
                switch type {
                case 0x03: name = decodeText(payload)
                case 0x04: instrument = decodeText(payload)
                case 0x51 where payload.count == 3:
                    let micros = Int(payload[0]) << 16 | Int(payload[1]) << 8 | Int(payload[2])
                    if micros > 0 {
                        tempos.append(MIDITempoEvent(beat: Double(tick) / tpq, bpm: 60_000_000.0 / Double(micros)))
                    }
                case 0x58 where payload.count >= 2:
                    if timeSignature == nil {
                        timeSignature = TimeSignature(Int(payload[0]), 1 << Int(payload[1]))
                    }
                case 0x2F:
                    break parsing
                default:
                    break
                }
            case 0xF0, 0xF7:
                let length = try reader.variableLength()
                _ = try reader.take(length)
                runningStatus = nil
            default:
                runningStatus = status
                let channel = Int(status & 0x0F)
                switch status & 0xF0 {
                case 0x80:
                    let key = Int(try reader.uint8())
                    _ = try reader.uint8()
                    closeNote(channel: channel, key: key, at: tick)
                case 0x90:
                    let key = Int(try reader.uint8())
                    let velocity = Int(try reader.uint8())
                    if velocity == 0 {
                        closeNote(channel: channel, key: key, at: tick)
                    } else {
                        openNotes[channel << 8 | key, default: []].append((tick, velocity))
                    }
                case 0xC0:
                    let value = Int(try reader.uint8())
                    if program == nil { program = value }
                case 0xD0:
                    _ = try reader.uint8()
                default: // 0xA0 aftertouch, 0xB0 controller, 0xE0 pitch bend
                    _ = try reader.uint8()
                    _ = try reader.uint8()
                }
            }
        }

        // Close any notes left hanging at the end of the track.
        for (slot, stack) in openNotes {
            for _ in stack { closeNote(channel: slot >> 8, key: slot & 0xFF, at: tick) }
        }

        notes.sort { ($0.startBeat, $0.key) < ($1.startBeat, $1.key) }
        return MIDITrackData(name: name, instrumentName: instrument, program: program, notes: notes)
    }

    private static func decodeText(_ bytes: [UInt8]) -> String? {
        let text = String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1)
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }
}

private struct ByteReader {
    let bytes: [UInt8]
    var position: Int
    let end: Int

    mutating func uint8() throws -> UInt8 {
        guard position < end else { throw MIDIParseError.truncated }
        defer { position += 1 }
        return bytes[position]
    }

    mutating func uint16() throws -> Int {
        Int(try uint8()) << 8 | Int(try uint8())
    }

    mutating func uint32() throws -> Int {
        Int(try uint16()) << 16 | Int(try uint16())
    }

    mutating func variableLength() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let byte = try uint8()
            value = value << 7 | Int(byte & 0x7F)
            if byte & 0x80 == 0 { return value }
        }
        throw MIDIParseError.malformed("variable-length quantity too long")
    }

    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, position + count <= end else { throw MIDIParseError.truncated }
        defer { position += count }
        return Array(bytes[position..<(position + count)])
    }
}

/// Snaps notes that already sit close to a grid line onto it, leaving the rest (triplets, swing,
/// deliberate pushes) where they are.
public enum MIDIQuantizer {
    /// - Parameters:
    ///   - grid: grid size in beats (0.25 = 1/16 notes).
    ///   - tolerance: how far off a line a note may be and still snap, in beats.
    /// - Returns: the notes (same-pitch notes that land together are merged), and how many of them start on the grid.
    public static func snap(_ notes: [MIDINote], grid: Double = 0.25, tolerance: Double = 0.0625) -> (notes: [MIDINote], onGrid: Int) {
        func snapped(_ beat: Double) -> Double? {
            let line = (beat / grid).rounded() * grid
            return abs(line - beat) <= tolerance ? line : nil
        }
        let result = notes.map { note -> MIDINote in
            var copy = note
            let start = snapped(note.startBeat) ?? note.startBeat
            let end = snapped(note.endBeat) ?? note.endBeat
            copy.startBeat = max(0, start)
            // A note too short to reach the next line keeps its own length.
            copy.durationBeats = end - copy.startBeat >= grid / 2 ? end - copy.startBeat : max(note.durationBeats, grid / 4)
            return copy
        }
        let merged = SunoImporter.removeOverlaps(result)
        let onGrid = merged.filter { abs($0.startBeat / grid - ($0.startBeat / grid).rounded()) < 1e-9 }.count
        return (merged, onGrid)
    }
}

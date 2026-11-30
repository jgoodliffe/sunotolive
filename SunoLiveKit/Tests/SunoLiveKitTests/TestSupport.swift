import AVFoundation
import Foundation
@testable import SunoLiveKit

/// Builds Standard MIDI Files byte-by-byte for tests.
struct SMFWriter {
    var ticksPerQuarter = 480
    var tracks: [[UInt8]] = []

    static func vlq(_ value: Int) -> [UInt8] {
        var buffer = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 {
            buffer.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
            rest >>= 7
        }
        return buffer
    }

    static func meta(_ type: UInt8, _ payload: [UInt8], delta: Int = 0) -> [UInt8] {
        vlq(delta) + [0xFF, type] + vlq(payload.count) + payload
    }

    static func tempo(_ bpm: Double) -> [UInt8] {
        let micros = Int(60_000_000 / bpm)
        return meta(0x51, [UInt8(micros >> 16 & 0xFF), UInt8(micros >> 8 & 0xFF), UInt8(micros & 0xFF)])
    }

    static func name(_ text: String) -> [UInt8] { meta(0x03, Array(text.utf8)) }

    /// Notes as (startTick, lengthTicks, key, velocity); emitted as note-on / note-off(vel 0) pairs.
    static func notes(_ notes: [(Int, Int, Int, Int)], channel: UInt8 = 0, program: UInt8? = nil) -> [UInt8] {
        var events: [(tick: Int, bytes: [UInt8])] = []
        if let program { events.append((0, [0xC0 | channel, program])) }
        for (start, length, key, velocity) in notes {
            events.append((start, [0x90 | channel, UInt8(key), UInt8(velocity)]))
            events.append((start + length, [0x90 | channel, UInt8(key), 0]))
        }
        events.sort { $0.tick < $1.tick }
        var out: [UInt8] = []
        var last = 0
        for event in events {
            out += vlq(event.tick - last) + event.bytes
            last = event.tick
        }
        return out
    }

    mutating func addTrack(_ body: [UInt8]) {
        tracks.append(body + Self.meta(0x2F, []))
    }

    func data(format: Int = 1) -> Data {
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        var bytes = Array("MThd".utf8) + be32(6) + be16(format) + be16(tracks.count) + be16(ticksPerQuarter)
        for track in tracks {
            bytes += Array("MTrk".utf8) + be32(track.count) + track
        }
        return Data(bytes)
    }
}

enum TestFiles {
    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SunoLiveKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func writeSine(to url: URL, seconds: Double, sampleRate: Double = 44_100, frequency: Double = 220) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ])
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for i in 0..<Int(frames) {
                samples[i] = Float(0.2 * sin(2 * .pi * frequency * Double(i) / sampleRate))
            }
        }
        try file.write(from: buffer)
    }

    static func zip(_ folder: URL, to destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", folder.path, destination.path]
        try process.run()
        process.waitUntilExit()
    }

    /// A fake Suno export: `Empty Arcade.zip` (mixdown + stems) and `Empty Arcade MIDI.zip`.
    static func makeSunoExport(in root: URL, bpm: Double = 104) throws -> [URL] {
        let audio = root.appendingPathComponent("Empty Arcade", isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        try writeSine(to: audio.appendingPathComponent("Empty Arcade.wav"), seconds: 4)
        try writeSine(to: audio.appendingPathComponent("Empty Arcade (Vocals).wav"), seconds: 4, frequency: 440)
        try writeSine(to: audio.appendingPathComponent("Empty Arcade (Drums).wav"), seconds: 4, frequency: 110)

        let midi = root.appendingPathComponent("Empty Arcade MIDI", isDirectory: true)
        try FileManager.default.createDirectory(at: midi, withIntermediateDirectories: true)

        var lead = SMFWriter()
        lead.addTrack(SMFWriter.tempo(bpm) + SMFWriter.name("Lead Vocal"))
        lead.addTrack(SMFWriter.notes([(0, 480, 60, 100), (480, 480, 62, 90), (960, 960, 64, 80)], program: 52))
        try lead.data().write(to: midi.appendingPathComponent("Empty Arcade (Lead Vocal).mid"))

        var drums = SMFWriter()
        drums.addTrack(SMFWriter.tempo(bpm))
        drums.addTrack(SMFWriter.notes([(0, 120, 36, 110), (480, 120, 38, 100), (960, 120, 36, 110)], channel: 9))
        try drums.data().write(to: midi.appendingPathComponent("Empty Arcade (Drum Kit).mid"))

        var pads = SMFWriter()
        pads.addTrack(SMFWriter.tempo(bpm))
        var padA = SMFWriter.name("Synth Pad") + SMFWriter.notes([(0, 1920, 48, 70)], program: 81)
        padA = Array(padA)
        pads.addTrack(padA)
        pads.addTrack(SMFWriter.name("Synth Pad") + SMFWriter.notes([(0, 1920, 55, 70)], channel: 1, program: 50))
        try pads.data().write(to: midi.appendingPathComponent("Empty Arcade (Pads).mid"))

        let audioZip = root.appendingPathComponent("Empty Arcade.zip")
        let midiZip = root.appendingPathComponent("Empty Arcade MIDI.zip")
        try zip(audio, to: audioZip)
        try zip(midi, to: midiZip)
        try FileManager.default.removeItem(at: audio)
        try FileManager.default.removeItem(at: midi)
        return [audioZip, midiZip]
    }
}

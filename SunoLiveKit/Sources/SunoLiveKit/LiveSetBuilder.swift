import Foundation

public struct AudioClipSource: Sendable {
    public var name: String
    /// Absolute location of the copied sample (inside the project's Samples folder).
    public var fileURL: URL
    /// Location relative to the project folder, e.g. `Samples/Imported/Vocals.wav`.
    public var relativePath: String
    public var sampleRate: Double
    public var frameCount: Int64
    public var fileSize: Int64

    public init(name: String, fileURL: URL, relativePath: String, sampleRate: Double, frameCount: Int64, fileSize: Int64) {
        self.name = name
        self.fileURL = fileURL
        self.relativePath = relativePath
        self.sampleRate = sampleRate
        self.frameCount = frameCount
        self.fileSize = fileSize
    }
}

public struct MIDIClipSource: Sendable {
    public var name: String
    public var notes: [MIDINote]

    public init(name: String, notes: [MIDINote]) {
        self.name = name
        self.notes = notes
    }
}

/// One track to create, in the order it should appear.
public struct TrackPlan {
    public enum Content {
        case group
        case audio(AudioClipSource)
        case midi(MIDIClipSource)
    }

    public var name: String
    public var color: Int
    public var content: Content
    /// Index of an earlier `.group` plan this track belongs to.
    public var parent: Int?
    public var devices: [XMLElement] = []
    /// Linear gain (1 = 0 dB), as Live stores it.
    public var volume: Double?
    /// -1 (left) ... 1 (right).
    public var pan: Double?
    public var muted = false
    public var armed = false

    public init(name: String, color: Int, content: Content, parent: Int? = nil) {
        self.name = name
        self.color = color
        self.content = content
        self.parent = parent
    }
}

/// Rewrites a base Live set so it contains the planned tracks and clips.
///
/// Tracks are cloned from "prototype" tracks found in the base set (or fallback sets from the same Live
/// install), then stripped and filled. This keeps every element Live expects without hand-writing the
/// ~900 lines of XML a track needs.
public final class LiveSetBuilder {
    public let set: LiveSet
    private let prototypeSources: [LiveSet]

    public init(base: LiveSet, prototypeSources: [LiveSet] = []) {
        set = base
        self.prototypeSources = prototypeSources
    }

    public func removeReturnTracks() {
        for track in set.returnTracks { track.detach() }
    }

    public func clearMainDevices() {
        set.mainTrack?.at("DeviceChain/DeviceChain/Devices")?.removeAllChildren()
    }

    public func build(_ plans: [TrackPlan], bpm: Double, timeSignature: TimeSignature = .fourFour) throws {
        try build(plans, tempo: .constant(bpm), timeSignature: timeSignature)
    }

    /// Builds the tracks. A tempo map with changes becomes tempo automation, and audio clips get warp
    /// markers that follow it, so they keep playing at their original speed.
    public func build(_ plans: [TrackPlan], tempo: TempoMap, timeSignature: TimeSignature = .fourFour) throws {
        guard let tracksElement = set.tracksElement else { throw LiveSetError.missingElement("Tracks") }
        let returnCount = set.returnTracks.count
        let sceneCount = set.liveSet.firstChild("Scenes")?.childElements().count ?? 0
        let needsGroup = plans.contains { if case .group = $0.content { true } else { false } }

        // Prototypes must be taken before the base set's own tracks are removed.
        let audioPrototype = try prototype("AudioTrack", returnCount: returnCount, sceneCount: sceneCount)
        let midiPrototype = try prototype("MidiTrack", returnCount: returnCount, sceneCount: sceneCount)
        let groupPrototype = needsGroup
            ? try prototype("GroupTrack", returnCount: returnCount, sceneCount: sceneCount) : nil
        // A group borrowed from another set may have had no returns, hence no sends to clone from.
        for track in [midiPrototype, groupPrototype].compactMap({ $0 }) {
            Self.borrowSends(into: track, from: audioPrototype, count: returnCount)
        }

        // Never reuse an id the old tracks had: returns or devices may still route to them.
        var nextTrackId = (set.tracks.compactMap { $0.intAttribute("Id") }.max() ?? 0) + 1
        for track in set.regularTracks { track.detach() }

        var pointees = PointeeAllocator(next: set.maxPointeeId())
        let insertIndex = (tracksElement.children ?? []).firstIndex { ($0 as? XMLElement)?.name == "ReturnTrack" }
            ?? tracksElement.childCount
        var trackIds: [Int] = []

        for (offset, plan) in plans.enumerated() {
            let track: XMLElement
            switch plan.content {
            case .group: track = groupPrototype!.deepCopy()
            case .audio: track = audioPrototype.deepCopy()
            case .midi: track = midiPrototype.deepCopy()
            }

            let id = nextTrackId
            nextTrackId += 1
            trackIds.append(id)
            track.setAttribute("Id", String(id))

            track.at("Name/EffectiveName")?.setLiveValue(plan.name)
            track.at("Name/UserName")?.setLiveValue(plan.name)
            track.firstChild("Color")?.setLiveValue(String(plan.color))
            let parentId = plan.parent.map { trackIds[$0] } ?? -1
            track.firstChild("TrackGroupId")?.setLiveValue(String(parentId))
            setOutput(track, toGroup: plan.parent != nil)

            if let volume = plan.volume {
                track.at("DeviceChain/Mixer/Volume/Manual")?.setLiveValue(LiveNumber.format(volume))
            }
            if let pan = plan.pan {
                track.at("DeviceChain/Mixer/Pan/Manual")?.setLiveValue(LiveNumber.format(pan))
            }
            track.at("DeviceChain/Mixer/Speaker/Manual")?.setLiveValue(plan.muted ? "false" : "true")

            switch plan.content {
            case .group:
                break
            case .audio(let source):
                let clip = try XMLElement(xmlString: Self.audioClipXML(source, tempo: tempo, timeSignature: timeSignature, color: plan.color))
                guard let events = track.at("DeviceChain/MainSequencer/Sample/ArrangerAutomation/Events") else {
                    throw LiveSetError.missingElement("AudioTrack/…/Sample/ArrangerAutomation/Events")
                }
                events.addChild(clip)
            case .midi(let source):
                let clip = try XMLElement(xmlString: Self.midiClipXML(source, timeSignature: timeSignature, color: plan.color))
                guard let events = track.at("DeviceChain/MainSequencer/ClipTimeable/ArrangerAutomation/Events") else {
                    throw LiveSetError.missingElement("MidiTrack/…/ClipTimeable/ArrangerAutomation/Events")
                }
                events.addChild(clip)
                track.at("DeviceChain/MainSequencer/Recorder/IsArmed")?.setLiveValue(plan.armed ? "true" : "false")
            }

            if !plan.devices.isEmpty, let devices = track.at("DeviceChain/DeviceChain/Devices") {
                for device in plan.devices { devices.addChild(device.deepCopy()) }
            }

            pointees.renumber(track)
            tracksElement.insertChild(track, at: insertIndex + offset)
        }

        set.liveSet.firstChild("NextPointeeId")?.setLiveValue(String(max(pointees.next, set.maxPointeeId())))
        setTempo(tempo)
        setTimeSignature(timeSignature)
        set.liveSet.at("Locators/Locators")?.removeAllChildren()
    }

    // MARK: - Prototypes

    private func prototype(_ kind: String, returnCount: Int, sceneCount: Int) throws -> XMLElement {
        for source in [set] + prototypeSources {
            guard let found = source.tracks.first(where: { $0.name == kind }) else { continue }
            let track = found.deepCopy()
            Self.strip(track)
            Self.resize(track.at("DeviceChain/Mixer/Sends"), child: "TrackSendHolder", to: returnCount)
            if sceneCount > 0 {
                Self.resize(track.at("DeviceChain/MainSequencer/ClipSlotList"), child: "ClipSlot", to: sceneCount)
                Self.resize(track.at("DeviceChain/FreezeSequencer/ClipSlotList"), child: "ClipSlot", to: sceneCount)
                Self.resize(track.firstChild("Slots"), child: "GroupTrackSlot", to: sceneCount)
            }
            // A group borrowed from a newer set (a user template or DefaultLiveSet with Live 12.4's
            // templates) brings freeze slots the base set's format doesn't allow on group tracks.
            if kind == "GroupTrack",
               !LiveFileFormat.groupTracksHaveFreezeSlots(set.root.attribute(forName: "MinorVersion")?.stringValue) {
                track.at("DeviceChain/FreezeSequencer/ClipSlotList")?.removeAllChildren()
            }
            return track
        }
        throw LiveSetError.missingPrototype(kind)
    }

    /// Empties a cloned track: no clips, devices, automation or take lanes; unity gain; unarmed.
    static func strip(_ track: XMLElement) {
        for sequencer in ["DeviceChain/MainSequencer", "DeviceChain/FreezeSequencer"] {
            guard let element = track.at(sequencer) else { continue }
            element.at("Sample/ArrangerAutomation/Events")?.removeAllChildren()
            element.at("ClipTimeable/ArrangerAutomation/Events")?.removeAllChildren()
            for slot in element.at("ClipSlotList")?.childElements("ClipSlot") ?? [] {
                slot.at("ClipSlot/Value")?.removeAllChildren()
            }
            element.at("Recorder/IsArmed")?.setLiveValue("false")
        }
        track.at("TakeLanes/TakeLanes")?.removeAllChildren()
        track.at("AutomationEnvelopes/Envelopes")?.removeAllChildren()
        track.at("DeviceChain/DeviceChain/Devices")?.removeAllChildren()
        track.at("DeviceChain/Mixer/Volume/Manual")?.setLiveValue("1")
        track.at("DeviceChain/Mixer/Pan/Manual")?.setLiveValue("0")
        track.at("DeviceChain/Mixer/Speaker/Manual")?.setLiveValue("true")
        track.at("DeviceChain/Mixer/SoloSink")?.setLiveValue("false")
        for send in track.at("DeviceChain/Mixer/Sends")?.childElements("TrackSendHolder") ?? [] {
            send.at("Send/Manual")?.setLiveValue("0.0003162277571") // -70 dB, Live's "off"
        }
        track.firstChild("TrackGroupId")?.setLiveValue("-1")
        track.firstChild("TrackUnfolded")?.setLiveValue("true")
        track.firstChild("Freeze")?.setLiveValue("false")
        track.at("Name/Annotation")?.setLiveValue("")
        track.at("Name/MemorizedFirstClipName")?.setLiveValue("")
    }

    static func borrowSends(into track: XMLElement, from donor: XMLElement, count: Int) {
        guard let sends = track.at("DeviceChain/Mixer/Sends"),
              sends.childElements("TrackSendHolder").count < count else { return }
        let donorHolders = donor.at("DeviceChain/Mixer/Sends")?.childElements("TrackSendHolder") ?? []
        guard donorHolders.count >= count else { return }
        sends.removeAllChildren()
        for holder in donorHolders.prefix(count) { sends.addChild(holder.deepCopy()) }
    }

    /// Grows (by cloning the last child) or shrinks a numbered list such as sends or clip slots.
    static func resize(_ parent: XMLElement?, child name: String, to count: Int) {
        guard let parent else { return }
        var items = parent.childElements(name)
        while items.count > count { items.removeLast().detach() }
        guard let template = items.last else { return }
        while items.count < count {
            let copy = template.deepCopy()
            copy.setAttribute("Id", String(items.count))
            parent.addChild(copy)
            items.append(copy)
        }
    }

    private func setOutput(_ track: XMLElement, toGroup: Bool) {
        guard let routing = track.at("DeviceChain/AudioOutputRouting") else { return }
        routing.firstChild("Target")?.setLiveValue(toGroup ? "AudioOut/GroupTrack" : "AudioOut/Main")
        routing.firstChild("UpperDisplayString")?.setLiveValue(toGroup ? "Group" : "Main")
        routing.firstChild("LowerDisplayString")?.setLiveValue("")
    }

    // MARK: - Tempo & time signature

    private func setTempo(_ map: TempoMap) {
        guard let main = set.mainTrack, let tempo = main.at("DeviceChain/Mixer/Tempo") else { return }
        let changes = map.changes
        tempo.firstChild("Manual")?.setLiveValue(LiveNumber.format(changes[0].bpm))
        guard let target = tempo.firstChild("AutomationTarget")?.attribute(forName: "Id")?.stringValue else { return }
        // Each change is a vertical step: the old tempo and the new one at the same beat.
        var events: [(time: Double, value: Double)] = [(Self.automationStart, changes[0].bpm)]
        for (previous, next) in zip(changes, changes.dropFirst()) {
            events.append((next.beat, previous.bpm))
            events.append((next.beat, next.bpm))
        }
        writeEnvelope(on: main, pointee: target, events: events)
    }

    /// Live's "before the song starts" time for an envelope's initial value.
    static let automationStart = -63072000.0

    /// Replaces a parameter's automation with `events` (FloatEvents), adding the envelope if there is none.
    private func writeEnvelope(on track: XMLElement, pointee: String, events: [(time: Double, value: Double)]) {
        guard let envelopes = track.at("AutomationEnvelopes/Envelopes") else { return }
        var envelope = envelopes.childElements("AutomationEnvelope").first { $0.at("EnvelopeTarget/PointeeId")?.liveValue == pointee }
        if envelope == nil {
            let id = envelopes.childElements("AutomationEnvelope").compactMap { $0.intAttribute("Id") }.max().map { $0 + 1 } ?? 0
            let created = try? XMLElement(xmlString: """
            <AutomationEnvelope Id="\(id)"><EnvelopeTarget><PointeeId Value="\(pointee)" /></EnvelopeTarget><Automation><Events /><AutomationTransformViewState><IsTransformPending Value="false" /><TimeAndValueTransforms /></AutomationTransformViewState></Automation></AutomationEnvelope>
            """)
            if let created { envelopes.addChild(created) }
            envelope = created
        }
        guard let list = envelope?.at("Automation/Events") else { return }
        list.removeAllChildren()
        for (index, event) in events.enumerated() {
            let element = XMLElement(name: "FloatEvent")
            element.setAttribute("Id", String(index))
            element.setAttribute("Time", LiveNumber.format(event.time))
            element.setAttribute("Value", LiveNumber.format(event.value))
            list.addChild(element)
        }
    }

    private func setTimeSignature(_ signature: TimeSignature) {
        guard let main = set.mainTrack, let element = main.at("DeviceChain/Mixer/TimeSignature") else { return }
        let value = String(signature.abletonEnumValue)
        element.firstChild("Manual")?.setLiveValue(value)
        if let target = element.firstChild("AutomationTarget")?.attribute(forName: "Id")?.stringValue {
            flattenEnvelope(on: main, pointee: target, to: value)
        }
    }

    /// Replaces any automation on a parameter with a single constant event (templates may have tempo automation).
    private func flattenEnvelope(on track: XMLElement, pointee: String, to value: String) {
        for envelope in track.at("AutomationEnvelopes/Envelopes")?.childElements("AutomationEnvelope") ?? []
        where envelope.at("EnvelopeTarget/PointeeId")?.liveValue == pointee {
            guard let events = envelope.at("Automation/Events"), let first = events.childElements().first else { continue }
            for extra in events.childElements().dropFirst() { extra.detach() }
            first.setAttribute("Value", value)
            first.setAttribute("Time", "-63072000")
        }
    }

    // MARK: - Clip XML

    static func audioClipXML(_ source: AudioClipSource, tempo: TempoMap, timeSignature: TimeSignature, color: Int) -> String {
        let seconds = source.sampleRate > 0 ? Double(source.frameCount) / source.sampleRate : 0
        let beats = LiveNumber.format(tempo.beat(atSeconds: seconds))
        // A warp marker at every tempo change inside the clip, so the audio plays at its original speed
        // while the project tempo follows the map.
        var markers: [(sec: Double, beat: Double)] = [(0, 0)]
        for change in tempo.changes where change.beat > 0 {
            let time = tempo.seconds(atBeat: change.beat)
            if time >= seconds { break }
            markers.append((time, change.beat))
        }
        markers.append((seconds, tempo.beat(atSeconds: seconds)))
        let warpMarkers = markers.enumerated().map { index, marker in
            "<WarpMarker Id=\"\(index)\" SecTime=\"\(LiveNumber.format(marker.sec))\" BeatTime=\"\(LiveNumber.format(marker.beat))\" />"
        }.joined()
        // Live checks this against the file and shows the clip offline if it doesn't match.
        let crc = SampleCRC.crc(ofFileAt: source.fileURL) ?? 0
        let modified = (try? FileManager.default.attributesOfItem(atPath: source.fileURL.path)[.modificationDate] as? Date)
            .map { Int($0.timeIntervalSince1970) } ?? Int(Date().timeIntervalSince1970)
        return """
        <AudioClip Id="0" Time="0">
        <LomId Value="0" /><LomIdView Value="0" />
        <CurrentStart Value="0" /><CurrentEnd Value="\(beats)" />
        <Loop><LoopStart Value="0" /><LoopEnd Value="\(beats)" /><StartRelative Value="0" /><LoopOn Value="false" /><OutMarker Value="\(beats)" /><HiddenLoopStart Value="0" /><HiddenLoopEnd Value="\(beats)" /></Loop>
        <Name Value="\(source.name.xmlEscaped)" /><Annotation Value="" /><Color Value="\(color)" />
        <LaunchMode Value="0" /><LaunchQuantisation Value="0" />
        \(timeSignatureXML(timeSignature))
        <Envelopes><Envelopes /></Envelopes>
        <ScrollerTimePreserver><LeftTime Value="0" /><RightTime Value="\(beats)" /></ScrollerTimePreserver>
        <TimeSelection><AnchorTime Value="0" /><OtherTime Value="0" /></TimeSelection>
        <Legato Value="false" /><Ram Value="false" />
        <GrooveSettings><GrooveId Value="-1" /></GrooveSettings>
        <Disabled Value="false" /><VelocityAmount Value="0" />
        \(followActionXML)
        \(gridXML(name: "Grid", snap: true))
        <FreezeStart Value="0" /><FreezeEnd Value="0" />
        <IsWarped Value="true" /><TakeId Value="1" /><IsInKey Value="true" />
        <ScaleInformation><Root Value="0" /><Name Value="0" /></ScaleInformation>
        <SampleRef>
        <FileRef><RelativePathType Value="3" /><RelativePath Value="\(source.relativePath.xmlEscaped)" /><Path Value="\(source.fileURL.path.xmlEscaped)" /><Type Value="2" /><LivePackName Value="" /><LivePackId Value="" /><OriginalFileSize Value="\(source.fileSize)" /><OriginalCrc Value="\(crc)" /></FileRef>
        <LastModDate Value="\(modified)" />
        <SourceContext />
        <SampleUsageHint Value="0" />
        <DefaultDuration Value="\(source.frameCount)" />
        <DefaultSampleRate Value="\(LiveNumber.format(source.sampleRate))" />
        </SampleRef>
        <Onsets><UserOnsets /><HasUserOnsets Value="false" /></Onsets>
        <WarpMode Value="0" />
        <GranularityTones Value="30" /><GranularityTexture Value="65" /><FluctuationTexture Value="25" />
        <TransientResolution Value="6" /><TransientLoopMode Value="2" /><TransientEnvelope Value="100" />
        <ComplexProFormants Value="100" /><ComplexProEnvelope Value="128" />
        <Sync Value="true" /><HiQ Value="true" /><Fade Value="true" />
        <Fades><FadeInLength Value="0" /><FadeOutLength Value="0" /><ClipFadesAreInitialized Value="true" /><CrossfadeInState Value="0" /><FadeInCurveSkew Value="0" /><FadeInCurveSlope Value="0" /><FadeOutCurveSkew Value="0" /><FadeOutCurveSlope Value="0" /><IsDefaultFadeIn Value="true" /><IsDefaultFadeOut Value="true" /></Fades>
        <PitchCoarse Value="0" /><PitchFine Value="0" /><SampleVolume Value="1" />
        <WarpMarkers>\(warpMarkers)</WarpMarkers>
        <SavedWarpMarkersForStretched />
        <MarkersGenerated Value="false" />
        <IsSongTempoLeader Value="false" />
        </AudioClip>
        """
    }

    static func midiClipXML(_ source: MIDIClipSource, timeSignature: TimeSignature, color: Int) -> String {
        let bar = timeSignature.beatsPerBar
        let lastBeat = source.notes.map(\.endBeat).max() ?? bar
        let end = LiveNumber.format(max(1, (lastBeat / bar).rounded(.up)) * bar)

        var noteId = 0
        let keyTracks = Dictionary(grouping: source.notes, by: \.key)
            .sorted { $0.key < $1.key }
            .enumerated()
            .map { index, entry -> String in
                let events = entry.value.sorted { $0.startBeat < $1.startBeat }.map { note -> String in
                    noteId += 1
                    return "<MidiNoteEvent Time=\"\(LiveNumber.format(note.startBeat))\" Duration=\"\(LiveNumber.format(note.durationBeats))\" "
                        + "Velocity=\"\(min(127, max(1, note.velocity)))\" OffVelocity=\"64\" NoteId=\"\(noteId)\" />"
                }.joined()
                return "<KeyTrack Id=\"\(index)\"><Notes>\(events)</Notes><MidiKey Value=\"\(entry.key)\" /></KeyTrack>"
            }
            .joined(separator: "\n")

        return """
        <MidiClip Id="0" Time="0">
        <LomId Value="0" /><LomIdView Value="0" />
        <CurrentStart Value="0" /><CurrentEnd Value="\(end)" />
        <Loop><LoopStart Value="0" /><LoopEnd Value="\(end)" /><StartRelative Value="0" /><LoopOn Value="false" /><OutMarker Value="\(end)" /><HiddenLoopStart Value="0" /><HiddenLoopEnd Value="\(end)" /></Loop>
        <Name Value="\(source.name.xmlEscaped)" /><Annotation Value="" /><Color Value="\(color)" />
        <LaunchMode Value="0" /><LaunchQuantisation Value="0" />
        \(timeSignatureXML(timeSignature))
        <Envelopes><Envelopes /></Envelopes>
        <ScrollerTimePreserver><LeftTime Value="0" /><RightTime Value="\(end)" /></ScrollerTimePreserver>
        <TimeSelection><AnchorTime Value="0" /><OtherTime Value="0" /></TimeSelection>
        <Legato Value="false" /><Ram Value="false" />
        <GrooveSettings><GrooveId Value="-1" /></GrooveSettings>
        <Disabled Value="false" /><VelocityAmount Value="0" />
        \(followActionXML)
        \(gridXML(name: "Grid", snap: true))
        <FreezeStart Value="0" /><FreezeEnd Value="0" />
        <IsWarped Value="true" /><TakeId Value="1" /><IsInKey Value="false" />
        <ScaleInformation><Root Value="0" /><Name Value="0" /></ScaleInformation>
        <Notes>
        <KeyTracks>
        \(keyTracks)
        </KeyTracks>
        <PerNoteEventStore><EventLists /></PerNoteEventStore>
        <NoteProbabilityGroups />
        <ProbabilityGroupIdGenerator><NextId Value="1" /></ProbabilityGroupIdGenerator>
        <NoteIdGenerator><NextId Value="\(noteId + 1)" /></NoteIdGenerator>
        </Notes>
        <BankSelectCoarse Value="-1" /><BankSelectFine Value="-1" /><ProgramChange Value="-1" />
        <NoteEditorFoldInZoom Value="-1" /><NoteEditorFoldInScroll Value="0" /><NoteEditorFoldOutZoom Value="-1" /><NoteEditorFoldOutScroll Value="0" /><NoteEditorFoldScaleZoom Value="-1" /><NoteEditorFoldScaleScroll Value="0" />
        <NoteSpellingPreference Value="0" /><AccidentalSpellingPreference Value="3" /><PreferFlatRootNote Value="false" />
        \(gridXML(name: "ExpressionGrid", snap: false))
        </MidiClip>
        """
    }

    private static func timeSignatureXML(_ signature: TimeSignature) -> String {
        "<TimeSignature><TimeSignatures><RemoteableTimeSignature Id=\"0\"><Numerator Value=\"\(signature.numerator)\" />"
            + "<Denominator Value=\"\(signature.denominator)\" /><Time Value=\"0\" /></RemoteableTimeSignature></TimeSignatures></TimeSignature>"
    }

    private static let followActionXML = """
    <FollowAction><FollowTime Value="4" /><IsLinked Value="true" /><LoopIterations Value="1" /><FollowActionA Value="4" /><FollowActionB Value="0" /><FollowChanceA Value="100" /><FollowChanceB Value="0" /><JumpIndexA Value="0" /><JumpIndexB Value="0" /><FollowActionEnabled Value="false" /></FollowAction>
    """

    private static func gridXML(name: String, snap: Bool) -> String {
        "<\(name)><FixedNumerator Value=\"1\" /><FixedDenominator Value=\"16\" /><GridIntervalPixel Value=\"20\" />"
            + "<Ntoles Value=\"2\" /><SnapToGrid Value=\"\(snap)\" /><Fixed Value=\"false\" /></\(name)>"
    }
}

/// Hands out fresh ids in the set-wide pointee namespace and rewrites a cloned track to use them.
struct PointeeAllocator {
    var next: Int

    mutating func renumber(_ root: XMLElement) {
        var mapping: [String: String] = [:]
        root.forEachDescendant { element in
            guard LiveSet.isPointee(element), let old = element.attribute(forName: "Id")?.stringValue else { return }
            let new = String(next)
            next += 1
            mapping[old] = new
            element.setAttribute("Id", new)
        }
        guard !mapping.isEmpty else { return }
        root.forEachDescendant { element in
            if element.name == "PointeeId", let old = element.liveValue, let new = mapping[old] {
                element.setLiveValue(new)
            }
        }
    }
}

import Foundation

public enum LiveSetError: Error, LocalizedError {
    case notALiveSet(String)
    case missingElement(String)
    case missingPrototype(String)
    case invalidPreset(String)

    public var errorDescription: String? {
        switch self {
        case .notALiveSet(let name): "\(name) is not an Ableton Live set."
        case .missingElement(let path): "The Live set is missing <\(path)>."
        case .missingPrototype(let kind): "No \(kind) was found to use as a starting point."
        case .invalidPreset(let name): "\(name) is not a device preset Live can load."
        }
    }
}

/// An Ableton Live set (`.als`): gzip-compressed XML.
public final class LiveSet {
    public let document: XMLDocument
    public let url: URL?

    public convenience init(url: URL) throws {
        let raw = try Data(contentsOf: url)
        let xml = Gzip.isGzipped(raw) ? try Gzip.decompress(raw) : raw
        try self.init(xmlData: xml, url: url)
    }

    public init(xmlData: Data, url: URL? = nil) throws {
        document = try XMLDocument(data: xmlData, options: [])
        self.url = url
        guard document.rootElement()?.name == "Ableton",
              document.rootElement()?.firstChild("LiveSet") != nil else {
            throw LiveSetError.notALiveSet(url?.lastPathComponent ?? "Document")
        }
    }

    public var root: XMLElement { document.rootElement()! }
    public var liveSet: XMLElement { root.firstChild("LiveSet")! }
    public var tracksElement: XMLElement? { liveSet.firstChild("Tracks") }
    public var tracks: [XMLElement] { tracksElement?.childElements() ?? [] }
    public var returnTracks: [XMLElement] { tracksElement?.childElements("ReturnTrack") ?? [] }
    public var regularTracks: [XMLElement] {
        tracks.filter { ["AudioTrack", "MidiTrack", "GroupTrack"].contains($0.name ?? "") }
    }

    /// Live 12+ calls it MainTrack; older sets use MasterTrack.
    public var mainTrack: XMLElement? { liveSet.firstChild("MainTrack") ?? liveSet.firstChild("MasterTrack") }

    /// e.g. "Ableton Live 12.1.5"
    public var creator: String { root.attribute(forName: "Creator")?.stringValue ?? "Ableton Live" }

    public func xmlData() -> Data {
        document.characterEncoding = "UTF-8"
        document.version = "1.0"
        return document.xmlData(options: [.nodePrettyPrint, .nodeCompactEmptyElement])
    }

    public func write(to url: URL) throws {
        try Gzip.compress(xmlData()).write(to: url, options: .atomic)
    }

    public static func trackName(_ track: XMLElement) -> String {
        if let user = track.at("Name/UserName")?.liveValue, !user.isEmpty { return user }
        return track.at("Name/EffectiveName")?.liveValue ?? ""
    }

    // MARK: - Pointee ids

    /// Elements whose `Id` lives in the set-wide pointee namespace (automation/modulation targets).
    static func isPointee(_ element: XMLElement) -> Bool {
        guard let name = element.name, element.attribute(forName: "Id") != nil else { return false }
        return name.hasSuffix("Target") || name == "Pointee" || name.hasPrefix("ControllerTargets.")
    }

    public func maxPointeeId() -> Int {
        var maximum = Int(liveSet.firstChild("NextPointeeId")?.liveValue ?? "") ?? 0
        liveSet.forEachDescendant { element in
            if Self.isPointee(element), let id = element.intAttribute("Id") { maximum = max(maximum, id + 1) }
        }
        return maximum
    }
}

/// Loads the device inside an Ableton device preset (`.adg` rack / `.adv` device), in the form a set stores it.
public enum LivePreset {
    public static func loadDevice(from url: URL) throws -> XMLElement {
        let raw = try Data(contentsOf: url)
        let xml = Gzip.isGzipped(raw) ? try Gzip.decompress(raw) : raw
        let document = try XMLDocument(data: xml, options: [])
        guard let root = document.rootElement() else { throw LiveSetError.invalidPreset(url.lastPathComponent) }
        // <Ableton><GroupDevicePreset|AbletonDevicePreset ...><Device><TheDevice/></Device>
        for preset in root.childElements() {
            if let device = device(fromPreset: preset) { return device }
        }
        throw LiveSetError.invalidPreset(url.lastPathComponent)
    }

    /// The device a preset element holds, as a set stores it.
    ///
    /// A rack preset doesn't keep its chains inside the rack device: the device's `Branches` is empty and
    /// each chain is a `…BranchPreset` in the preset's `BranchPresets`, holding presets for its devices and
    /// mixer. Copying only the device gives an empty rack that makes no sound, so each chain is rebuilt in
    /// the form Live saves in a set, recursively for racks inside racks. Live 12 and 13 use the same
    /// layout.
    static func device(fromPreset preset: XMLElement) -> XMLElement? {
        guard let device = preset.firstChild("Device")?.childElements().first?.deepCopy() else { return nil }
        if let presets = preset.firstChild("BranchPresets"), let branches = device.firstChild("Branches"),
           branches.childElements().isEmpty {
            for (index, branchPreset) in presets.childElements().enumerated() {
                if let branch = branch(from: branchPreset, index: index, isReturn: false) { branches.addChild(branch) }
            }
        }
        if let presets = preset.firstChild("ReturnBranchPresets"), let branches = device.firstChild("ReturnBranches"),
           branches.childElements().isEmpty {
            for (index, branchPreset) in presets.childElements().enumerated() {
                if let branch = branch(from: branchPreset, index: index, isReturn: true) { branches.addChild(branch) }
            }
        }
        return device
    }

    private enum BranchKind {
        case instrument, drum, audioEffect, midiEffect, ret

        init?(presetName: String, isReturn: Bool) {
            switch presetName {
            case _ where isReturn: self = .ret
            case "InstrumentBranchPreset": self = .instrument
            case "DrumBranchPreset": self = .drum
            case "AudioEffectBranchPreset": self = .audioEffect
            case "MidiEffectBranchPreset": self = .midiEffect
            default: return nil
            }
        }

        var elementName: String {
            switch self {
            case .instrument: "InstrumentBranch"
            case .drum: "DrumBranch"
            case .audioEffect: "AudioEffectBranch"
            case .midiEffect: "MidiEffectBranch"
            case .ret: "ReturnBranch"
            }
        }

        var chainName: String {
            switch self {
            case .instrument, .drum: "MidiToAudioDeviceChain"
            case .audioEffect, .ret: "AudioToAudioDeviceChain"
            case .midiEffect: "MidiToMidiDeviceChain"
            }
        }
    }

    /// Turns a `…BranchPreset` into the chain element a set stores in the rack's `Branches`.
    private static func branch(from preset: XMLElement, index: Int, isReturn: Bool) -> XMLElement? {
        guard let name = preset.name, let kind = BranchKind(presetName: name, isReturn: isReturn) else { return nil }

        let devices = XMLElement(name: "Devices")
        for devicePreset in preset.firstChild("DevicePresets")?.childElements() ?? [] {
            guard let device = device(fromPreset: devicePreset) else { continue }
            // Every device in a preset is saved with Id 0, but a set's lists need distinct ids, or Live
            // refuses the whole set as corrupt ("Non-unique list ids").
            device.setAttribute("Id", String(devices.childCount))
            devices.addChild(device)
        }
        let userName = preset.firstChild("Name")?.liveValue ?? ""
        // Live names an unnamed chain after its first named device.
        let effectiveName = userName.isEmpty
            ? devices.childElements().lazy.compactMap { $0.firstChild("UserName")?.liveValue }.first { !$0.isEmpty } ?? ""
            : userName

        let branch = XMLElement(name: kind.elementName)
        branch.setAttribute("Id", String(index))
        branch.addChild(value("LomId", "0"))
        let nameElement = XMLElement(name: "Name")
        nameElement.addChild(value("EffectiveName", effectiveName))
        nameElement.addChild(value("UserName", userName))
        nameElement.addChild(value("Annotation", ""))
        nameElement.addChild(value("MemorizedFirstClipName", ""))
        branch.addChild(nameElement)
        branch.addChild(value("IsSelected", index == 0 ? "true" : "false"))

        let chain = XMLElement(name: kind.chainName)
        chain.setAttribute("Id", "0")
        chain.addChild(devices)
        chain.addChild(XMLElement(name: "SignalModulations"))
        let deviceChain = XMLElement(name: "DeviceChain")
        deviceChain.addChild(chain)
        branch.addChild(deviceChain)

        branch.addChild(copied("BranchSelectorRange", from: preset) ?? {
            let range = XMLElement(name: "BranchSelectorRange")
            for part in ["Min", "Max", "CrossfadeMin", "CrossfadeMax"] { range.addChild(value(part, "0")) }
            return range
        }())
        branch.addChild(copied("IsSoloed", from: preset) ?? value("IsSoloed", "false"))
        branch.addChild(copied("SessionViewBranchWidth", from: preset) ?? value("SessionViewBranchWidth", "55"))
        branch.addChild(value("IsHighlightedInSessionView", "false"))
        // A preset's <SourceContext><BranchSourceContext/></SourceContext> is wrapped in a <Value> in a set.
        let sourceContext = XMLElement(name: "SourceContext")
        let sourceValue = XMLElement(name: "Value")
        for child in preset.firstChild("SourceContext")?.childElements() ?? [] { sourceValue.addChild(child.deepCopy()) }
        sourceContext.addChild(sourceValue)
        branch.addChild(sourceContext)
        branch.addChild(value("Color", preset.firstChild("DocumentColorIndex")?.liveValue ?? "0"))
        branch.addChild(copied("AutoColored", from: preset) ?? value("AutoColored", "true"))
        branch.addChild(copied("AutoColorScheme", from: preset) ?? value("AutoColorScheme", "0"))
        branch.addChild(value("SoloActivatedInSessionMixer", "false"))
        let devicesList = XMLElement(name: "DevicesListWrapper")
        devicesList.setAttribute("LomId", "0")
        branch.addChild(devicesList)

        // The chain's mixer is the AudioBranchMixerDevice in the preset's MixerPreset, renamed.
        let mixer = XMLElement(name: "MixerDevice")
        for child in preset.at("MixerPreset")?.childElements().first?.firstChild("Device")?.childElements().first?.childElements() ?? [] {
            mixer.addChild(child.deepCopy())
        }
        let zone = copied("ZoneSettings", from: preset)
        switch kind {
        case .instrument:
            branch.addChild(mixer)
            if let zone { branch.addChild(zone) }
        case .drum:
            // A drum pad's note settings are its ZoneSettings in a preset and its BranchInfo in a set.
            branch.addChild(mixer)
            if let zone {
                let info = XMLElement(name: "BranchInfo")
                for child in zone.childElements() { info.addChild(child.deepCopy()) }
                branch.addChild(info)
            }
        case .midiEffect:
            if let zone { branch.addChild(zone) }
            branch.addChild(mixer)
        case .audioEffect, .ret:
            branch.addChild(mixer)
        }
        return branch
    }

    private static func value(_ name: String, _ value: String) -> XMLElement {
        let element = XMLElement(name: name)
        element.setAttribute("Value", value)
        return element
    }

    private static func copied(_ name: String, from element: XMLElement) -> XMLElement? {
        element.firstChild(name)?.deepCopy()
    }
}

// MARK: - XML helpers

extension XMLElement {
    func firstChild(_ name: String) -> XMLElement? {
        for node in children ?? [] {
            if let element = node as? XMLElement, element.name == name { return element }
        }
        return nil
    }

    func childElements(_ name: String? = nil) -> [XMLElement] {
        (children ?? []).compactMap { node in
            guard let element = node as? XMLElement else { return nil }
            return name == nil || element.name == name ? element : nil
        }
    }

    /// Path of child element names separated by "/", e.g. `DeviceChain/Mixer/Volume/Manual`.
    func at(_ path: String) -> XMLElement? {
        var current: XMLElement? = self
        for part in path.split(separator: "/") {
            current = current?.firstChild(String(part))
        }
        return current
    }

    /// The `Value` attribute Ableton uses for almost every scalar.
    var liveValue: String? { attribute(forName: "Value")?.stringValue }

    func setLiveValue(_ newValue: String) { setAttribute("Value", newValue) }

    func intAttribute(_ name: String) -> Int? {
        attribute(forName: name)?.stringValue.flatMap { Int($0) }
    }

    func setAttribute(_ name: String, _ value: String) {
        if let attribute = attribute(forName: name) {
            attribute.stringValue = value
        } else if let node = XMLNode.attribute(withName: name, stringValue: value) as? XMLNode {
            addAttribute(node)
        }
    }

    func removeAllChildren() { setChildren(nil) }

    func deepCopy() -> XMLElement {
        // swiftlint:disable:next force_cast
        copy() as! XMLElement
    }

    func forEachDescendant(_ body: (XMLElement) -> Void) {
        var stack = childElements().reversed() as [XMLElement]
        while let element = stack.popLast() {
            body(element)
            stack.append(contentsOf: element.childElements().reversed())
        }
    }

    func descendants(named name: String) -> [XMLElement] {
        var found: [XMLElement] = []
        forEachDescendant { if $0.name == name { found.append($0) } }
        return found
    }
}

enum LiveNumber {
    /// Formats numbers the way Live expects: no exponent notation, no trailing zeros.
    static func format(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var text = String(format: "%.12f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

extension String {
    var xmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

/// The format a Live file (set or preset) was saved in.
public enum LiveFileFormat {
    /// The root element's `MinorVersion`, e.g. "12.0_12117" or "13.0_13013".
    public static func minorVersion(of url: URL) -> String? {
        guard let raw = try? Data(contentsOf: url),
              let xml = Gzip.isGzipped(raw) ? try? Gzip.decompress(raw) : raw else { return nil }
        let head = String(decoding: xml.prefix(1024), as: UTF8.self)
        guard let range = head.range(of: #"MinorVersion="([^"]+)""#, options: .regularExpression) else { return nil }
        return String(head[range].dropFirst("MinorVersion=\"".count).dropLast())
    }

    /// The build number at the end of a `MinorVersion`, e.g. 12117 for "12.0_12117".
    public static func build(of minorVersion: String) -> Int? {
        minorVersion.split(separator: "_").last.flatMap { Int($0) }
    }

    /// The oldest format known to give group tracks freeze clip slots. Live's 12.4 templates (12.0_12402)
    /// have one per scene; a 12.1 set (12.0_12117) must have none, or Live calls it corrupt: "List of
    /// group track freeze sequencer slots not empty".
    static let firstBuildWithGroupFreezeSlots = 12402

    /// Whether a group track in a set of this format keeps freeze clip slots. Unknown formats keep them.
    public static func groupTracksHaveFreezeSlots(_ minorVersion: String?) -> Bool {
        guard let minorVersion, let build = build(of: minorVersion) else { return true }
        return build >= firstBuildWithGroupFreezeSlots
    }
}

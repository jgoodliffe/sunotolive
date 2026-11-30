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

/// Loads the device inside an Ableton device preset (`.adg` rack / `.adv` device).
public enum LivePreset {
    public static func loadDevice(from url: URL) throws -> XMLElement {
        let raw = try Data(contentsOf: url)
        let xml = Gzip.isGzipped(raw) ? try Gzip.decompress(raw) : raw
        let document = try XMLDocument(data: xml, options: [])
        guard let root = document.rootElement() else { throw LiveSetError.invalidPreset(url.lastPathComponent) }
        // <Ableton><GroupDevicePreset|DevicePreset ...><Device><TheDevice/></Device>
        for preset in root.childElements() {
            if let device = preset.firstChild("Device")?.childElements().first {
                return device.deepCopy()
            }
        }
        throw LiveSetError.invalidPreset(url.lastPathComponent)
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

/// Terminal colours for the summary, `diff` and the intent table. Renderers take a style and apply it after padding,
/// so with colour off (the default) the text is exactly the plain text, and with it on only escape codes are added.
public struct Style: Sendable {
    public let colour: Bool
    public init(colour: Bool) { self.colour = colour }
    public static let plain = Style(colour: false)

    public func paint(_ text: String, _ code: String) -> String {
        colour && !text.isEmpty ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }
    public func bold(_ text: String) -> String { paint(text, "1") }
    public func dim(_ text: String) -> String { paint(text, "2") }
    public func red(_ text: String) -> String { paint(text, "31") }
    public func green(_ text: String) -> String { paint(text, "32") }
    public func yellow(_ text: String) -> String { paint(text, "33") }
    public func cyan(_ text: String) -> String { paint(text, "36") }

    /// A 0–10 score: green from 8 (competent hand routing), yellow from 6, red below.
    public func score(_ text: String, _ value: Double?, bold: Bool = false) -> String {
        guard let value else { return dim(text) }
        let code = value >= 8 ? "32" : value >= 6 ? "33" : "31"
        return paint(text, bold ? "1;" + code : code)
    }

    /// A finding's severity: major red, minor yellow, info dim.
    public func severity(_ text: String, _ severity: String?) -> String {
        switch severity {
        case "major": red(text)
        case "minor": yellow(text)
        default: dim(text)
        }
    }

    /// The product line every printed output starts its body with.
    public func product() -> String { bold(CopperBench.displayName) + " " + CopperBench.version }

    /// Removes the escape codes this type adds.
    public static func strip(_ text: String) -> String {
        var out = "", escape = false
        for c in text {
            if escape { if c == "m" { escape = false }; continue }
            if c == "\u{1B}" { escape = true; continue }
            out.append(c)
        }
        return out
    }
}

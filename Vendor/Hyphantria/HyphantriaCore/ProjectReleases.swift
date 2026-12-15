import Foundation

/// One release of production files, numbered YY.N: the two-digit year it was
/// made and one sequence per project that keeps counting across years
/// (26.14 is followed by 27.15).
public struct ProjectRelease: Codable, Hashable, Sendable {
    /// Two-digit year.
    public var year: Int
    public var sequence: Int
    /// Day of release, `yyyy-MM-dd`.
    public var date: String
    /// Assembly variant name; nil for Base Design.
    public var variant: String?
    public var note: String?

    public static func number(year: Int, sequence: Int) -> String { String(format: "%02d.%d", year % 100, sequence) }

    /// Two-digit year of `date` in the user's calendar.
    public static func year(of date: Date) -> Int { Calendar.current.component(.year, from: date) % 100 }

    /// Board text containing this token shows the release number: the next one
    /// in the editor, the one being made in released files.
    public static let silkscreenToken = "${RELEASE}"
}

public extension Project {
    var projectReleases: [ProjectRelease] {
        get { releases ?? [] }
        set { releases = newValue.isEmpty ? nil : newValue }
    }

    /// The last release's sequence plus one, so an override carries on from
    /// where it was set, even below an earlier number.
    var nextReleaseSequence: Int { (projectReleases.last?.sequence ?? 0) + 1 }

    func nextReleaseNumber(on date: Date = .now) -> String {
        ProjectRelease.number(year: ProjectRelease.year(of: date), sequence: nextReleaseSequence)
    }

}

public extension PCBGraphic {
    /// The text as drawn and fabricated, with the release token filled in.
    func displayText(release: String) -> String {
        (text ?? "").replacingOccurrences(of: ProjectRelease.silkscreenToken, with: release)
    }
}

public extension Project {
    /// Board graphics as drawn: the release token shows `release`, by default
    /// the number the next release would get.
    func pcbDisplayGraphics(release: String? = nil) -> [PCBGraphic] {
        let graphics = pcbGraphics
        guard graphics.contains(where: { $0.kind == .text && $0.text?.contains(ProjectRelease.silkscreenToken) == true }) else { return graphics }
        let number = release ?? nextReleaseNumber()
        return graphics.map { graphic in
            guard graphic.kind == .text else { return graphic }
            var shown = graphic
            shown.text = graphic.displayText(release: number)
            return shown
        }
    }
}

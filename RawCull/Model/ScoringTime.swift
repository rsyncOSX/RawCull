import Foundation

enum ScoringTime {
    /// "about 12 min", rounded up, because an estimate in seconds would look exact.
    static func text(seconds: Double) -> String {
        guard seconds >= 60 else { return String(localized: "less than a minute") }
        let minutes = Duration.seconds((seconds / 60).rounded(.up) * 60)
        return String(localized: "about \(minutes.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))")
    }
}

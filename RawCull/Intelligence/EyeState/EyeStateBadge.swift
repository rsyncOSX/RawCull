import SwiftUI

/// Eye state under one face crop on the face strip. `nil` while the state is loading
/// or when it couldn't be measured.
struct EyeStateBadge: View {
    let face: FaceEyeState?

    var body: some View {
        let presentation = Self.presentation(for: face)
        Label {
            Text(presentation.title)
        } icon: {
            Image(systemName: presentation.symbol)
        }
        .font(.caption2)
        .foregroundStyle(presentation.tint.color)
        .help(Text(presentation.help))
        .accessibilityElement(children: .combine)
    }

    nonisolated enum Tint: Equatable, Sendable {
        case open
        case closed
        case neutral

        var color: Color {
            switch self {
            case .open: .green
            case .closed: .red
            case .neutral: .secondary
            }
        }
    }

    nonisolated struct Presentation: Equatable, Sendable {
        let symbol: String
        let title: String
        let tint: Tint
        let help: String
    }

    nonisolated static func presentation(for face: FaceEyeState?) -> Presentation {
        guard let face else {
            return Presentation(symbol: "eye", title: String(localized: "Eyes…"), tint: .neutral,
                                help: String(localized: "Eye state isn't available yet."))
        }
        let contours = [face.left, face.right].map(describe).joined(separator: ", ")
        let detail = face.decidedByModel
            ? String(localized: "Judged by the eye model; eye contours: \(contours)")
            : String(localized: "Eye contours: \(contours)")
        switch face.state {
        case .open:
            return Presentation(symbol: "eye", title: String(localized: "Eyes open"), tint: .open,
                                help: String(localized: "Eyes open. \(detail)."))

        case .closed:
            return Presentation(symbol: "eye.slash", title: String(localized: "Eyes closed"), tint: .closed,
                                help: String(localized: "At least one eye looks closed. \(detail)."))

        case .unknown:
            return Presentation(symbol: "questionmark.circle", title: String(localized: "Eyes unclear"), tint: .neutral,
                                help: String(localized: "Eye state couldn't be determined. \(detail)."))
        }
    }

    private nonisolated static func describe(_ eye: EyeMeasurement) -> String {
        let aperture = eye.aperture.map { String(format: "%.2f", $0) }
        switch (eye.state, eye.reason) {
        case (.open, _): return String(localized: "open (\(aperture ?? "–"))")
        case (.closed, _): return String(localized: "closed (\(aperture ?? "–"))")
        case (_, .faceTurned?): return String(localized: "face turned")
        case (_, .eyeTooSmall?): return String(localized: "eye too small")
        case (_, .ambiguousAperture?): return String(localized: "unclear (\(aperture ?? "–"))")
        case (_, .noLandmarks?), (_, .eyeNotFound?), (_, nil): return String(localized: "not found")
        }
    }
}

#Preview("Eye state badges") {
    let open = EyeMeasurement(state: .open, aperture: 0.31, widthPixels: 24, reason: nil)
    let closed = EyeMeasurement(state: .closed, aperture: 0.06, widthPixels: 23, reason: nil)
    VStack(alignment: .leading) {
        EyeStateBadge(face: FaceEyeState(id: 0, left: open, right: open, yawRadians: 0.1))
        EyeStateBadge(face: FaceEyeState(id: 1, left: closed, right: open, yawRadians: 0))
        EyeStateBadge(face: FaceEyeState(id: 2, left: .unknown(.faceTurned), right: .unknown(.faceTurned), yawRadians: 0.9))
        EyeStateBadge(face: FaceEyeState(id: 3, left: open, right: open, yawRadians: 0,
                                         model: EyeModelVerdict(state: .closed, answer: "closed")))
        EyeStateBadge(face: nil)
    }
    .padding()
}

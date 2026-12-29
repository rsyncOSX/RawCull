//
//  FocusLanding.swift
//  RawCull
//

import CoreGraphics
import Foundation

/// Where the camera's focus point landed, compared with the animal or its head.
///
/// It says where the camera focused, not that focus succeeded, so it is shown beside the
/// measured sharpness and never rates, hides or moves a photo.
nonisolated enum FocusLanding: String, Codable, Sendable {
    case onSubject
    case offSubject
    /// Too close to the edge of the outline to call.
    case unclear
    /// The camera recorded no focus point, or Sony's placeholder in the middle.
    case noFocusPoint

    /// Raise it when a change alters the answers.
    static let version = 1
    /// The focus point is a small area with some error. This share of the longer side is
    /// looked at around it.
    static let margin = 0.015
    /// Share of that circle that must be on the subject to call the point on it.
    private static let onShare = 0.75

    /// `masks` are white on the subject, cover the whole upright frame and count together,
    /// so focus on any one animal in a flock is on the subject. `focusPoint` is 0…1 from the
    /// top left. Nil when there is a point but no mask to compare it with.
    init?(focusPoint: CGPoint?, masks: [CGImage]) {
        guard let focusPoint, !SubjectOutlineDetail.isFocusPlaceholder(focusPoint) else {
            self = .noFocusPoint
            return
        }
        var covered: [Bool] = []
        var size: (width: Int, height: Int)?
        for mask in masks {
            let width = mask.width, height = mask.height
            if let size, size != (width, height) {
                continue
            }
            guard let pixels = SubjectOutlineDetail.grayPixels(mask) else { continue }
            let radius = max(1, Self.margin * Double(max(width, height)))
            let centerX = min(max(focusPoint.x, 0), 1) * Double(width)
            let centerY = min(max(focusPoint.y, 0), 1) * Double(height)
            var inside: [Bool] = []
            // Only the part of the circle inside the frame counts.
            for y in max(0, Int(centerY - radius)) ... max(0, min(height - 1, Int(centerY + radius))) {
                for x in max(0, Int(centerX - radius)) ... max(0, min(width - 1, Int(centerX + radius))) {
                    let dx = Double(x) + 0.5 - centerX, dy = Double(y) + 0.5 - centerY
                    if dx * dx + dy * dy <= radius * radius, x < width, y < height {
                        inside.append(pixels[y * width + x] > 127)
                    }
                }
            }
            if size == nil {
                size = (width, height)
                covered = inside
            } else {
                covered = zip(covered, inside).map { $0 || $1 }
            }
        }
        guard !covered.isEmpty else { return nil }
        let share = Double(covered.count { $0 }) / Double(covered.count)
        self = share >= Self.onShare ? .onSubject : share == 0 ? .offSubject : .unclear
    }

    /// The line beside the photo. `isSoft` is the soft-frame label of the same frame.
    func title(isSoft: Bool) -> String {
        switch self {
        case .onSubject: isSoft
            ? String(localized: "On subject, but soft")
            : String(localized: "Focus on subject")

        case .offSubject: String(localized: "Focus landed off the subject")
        case .unclear: String(localized: "Focus at the subject’s edge, unclear")
        case .noFocusPoint: String(localized: "No focus point recorded")
        }
    }
}

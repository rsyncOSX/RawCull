//
//  SubjectHeadDetail.swift
//  RawCull
//

import CoreGraphics
import Foundation

/// Sharpness of the animal's head in the full-size preview, on a fixed scale.
///
/// The outline score only compares frames within a burst, so it can't see that a whole burst is
/// soft. The head has eyes, bill and fine feathers in nearly every pose, so one limit works
/// across bursts. The limit comes from 106 tagged photos from two cameras; see
/// Docs/Results/2026-12-19-soft-frames-tagged.md in RawCull-test.
nonisolated enum SubjectHeadDetail {
    /// Raise it when a change alters the numbers.
    static let version = 1
    /// Below this the head is possibly soft. Of the tagged photos, none scored between 0.037 and 0.047.
    static let possiblySoftLimit: Float = 0.042

    /// Less than in the outline score, to keep the finest detail.
    private static let blurRadius: Float = 1

    /// Strength of the finest detail inside `head`, a mask that covers the whole frame. Nil
    /// when the head is too small to measure.
    @concurrent
    static func score(_ image: CGImage, inside head: CGImage) async -> Float? {
        guard let mask = SubjectOutlineDetail.grayPixels(head) else { return nil }
        return SubjectOutlineDetail.detail(
            in: image, mask: mask, width: head.width, height: head.height, blurRadius: blurRadius, edge: 0,
        )?.strength
    }
}

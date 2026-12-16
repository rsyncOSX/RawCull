import Foundation
import RawCullCore

/// What the soft-frame check says about one burst. When the catalog was already scored inside
/// the outline, those scores answer the same question and the burst counts as checked.
struct BurstSoftFrames: Equatable {
    private(set) var isChecked = false
    private(set) var frames: [FileItem.ID: SoftFrameCheck.Frame] = [:]

    init() {}

    init(burst: [FileItem], check: SoftFrameCheck?, sharpness: SharpnessScoringModel) {
        let scores = burst.compactMap { sharpness.scores[$0.id] }.filter(\.isFinite)
        if sharpness.currentScoresUseOutline, burst.count > 1, scores.count == burst.count,
           let best = scores.max(), best > 0
        {
            isChecked = true
            frames = Dictionary(burst.compactMap { file in
                sharpness.scores[file.id].map { (file.id, .init(burstRelative: $0 / best, region: nil)) }
            }, uniquingKeysWith: { first, _ in first })
        } else if let check, check.isChecked(burst) {
            isChecked = true
            frames = check.frames(in: burst)
        }
    }

    var possiblySoftCount: Int {
        frames.values.count { $0.label == .possiblySoft }
    }

    func isPossiblySoft(_ id: FileItem.ID) -> Bool {
        frames[id]?.label == .possiblySoft
    }

    /// The numbers behind *Sharpest* and the Sharpness order. A checked burst uses the check,
    /// otherwise one frame could be both the sharpest and possibly soft.
    func sharpnessScores(standard: [FileItem.ID: Float]) -> [FileItem.ID: Float] {
        frames.isEmpty ? standard : frames.mapValues(\.burstRelative)
    }

    /// The next possibly soft frame after `current`, starting over at the end.
    func nextPossiblySoft(after current: FileItem.ID?, in files: [FileItem]) -> FileItem? {
        let start = files.firstIndex { $0.id == current }.map { $0 + 1 } ?? 0
        return (files[start...] + files[..<start]).first { isPossiblySoft($0.id) }
    }

    /// The line beside the image, for example "Possibly soft · 42 % of the burst's sharpest · on the subject".
    func evidence(for id: FileItem.ID) -> BurstSoftFrameEvidence? {
        frames[id].map(BurstSoftFrameEvidence.init(frame:))
    }
}

struct BurstSoftFrameEvidence: Equatable {
    let text: String
    let help: String
    let isPossiblySoft: Bool

    init(frame: SoftFrameCheck.Frame) {
        isPossiblySoft = frame.label == .possiblySoft
        let label = switch frame.label {
        case .sharp: String(localized: "Sharp")
        case .good: String(localized: "Good")
        case .possiblySoft: String(localized: "Possibly soft")
        }
        let share = frame.burstRelative.formatted(.percent.precision(.fractionLength(0)))
        var parts = [label, String(localized: "\(share) of the burst’s sharpest")]
        switch frame.region {
        case .outline:
            parts.append(String(localized: "measured on the subject"))
            help = String(localized: "Fine detail inside the subject’s outline, compared with the sharpest frame in this burst.")

        case .focusPoint:
            parts.append(String(localized: "measured around the focus point"))
            help = String(localized: "No usable subject outline was found in this frame, so it was measured around the focus point. Compare it with care.")

        case .wholeFrame:
            parts.append(String(localized: "measured over the whole frame"))
            help = String(localized: "No usable subject outline or focus point was found in this frame, so it was measured over the whole frame. Compare it with care.")

        case nil:
            help = String(localized: "From the catalog’s outline scores, compared with the sharpest frame in this burst.")
        }
        text = parts.joined(separator: " · ")
    }
}

/// What the Check for Soft Frames button shows.
enum SoftFrameButtonState: Equatable {
    case ready
    case modelMissing
    case blocked(String)
    case preparing
    case checking(current: Int, total: Int)
    case cancelling
    case checked(possiblySoft: Int)

    /// Nil when there is nothing to compare, so no button is shown.
    init?(burst: [FileItem], softFrames: BurstSoftFrames, check: SoftFrameCheck, isCatalogBusy: Bool) {
        guard burst.count > 1 else { return nil }
        if check.isRunning, check.batch == nil, check.covers(burst) {
            self = switch check.phase {
            case .preparing: .preparing
            case .cancelling: .cancelling
            default: .checking(current: min(check.completedPhotos + 1, check.totalPhotos), total: check.totalPhotos)
            }
        } else if softFrames.isChecked {
            self = .checked(possiblySoft: softFrames.possiblySoftCount)
        } else if check.isModelMissing {
            self = .modelMissing
        } else if check.isRunning {
            self = .blocked(check.batch == nil
                ? String(localized: "Another burst is being checked.")
                : String(localized: "Many bursts are being checked from Burst Groups."))
        } else if check.isBlockedByOtherAIWork {
            self = .blocked(String(localized: "Another AI task is running."))
        } else if isCatalogBusy {
            self = .blocked(String(localized: "Available when catalog preparation finishes."))
        } else {
            self = .ready
        }
    }
}

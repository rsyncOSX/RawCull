import Foundation
import RawCullCore

/// What the soft-frame check says about one burst.
struct BurstSoftFrames: Equatable {
    private(set) var isChecked = false
    private(set) var frames: [FileItem.ID: SoftFrameCheck.Frame] = [:]

    init() {}

    init(burst: [FileItem], check: SoftFrameCheck?) {
        guard let check, check.isChecked(burst) else { return }
        isChecked = true
        frames = check.frames(in: burst)
    }

    var possiblySoftCount: Int {
        frames.values.count { $0.label == .possiblySoft }
    }

    func isPossiblySoft(_ id: FileItem.ID) -> Bool {
        frames[id]?.label == .possiblySoft
    }

    func hasNoSubject(_ id: FileItem.ID) -> Bool {
        frames[id]?.label == .noSubject
    }

    func isFocusOffSubject(_ id: FileItem.ID) -> Bool {
        frames[id]?.landing == .offSubject
    }

    /// What the burst list says about a checked burst, for example "2 possibly soft · 1 off
    /// subject". Nil until the whole burst is checked.
    var listSummary: (text: String, hasMarks: Bool)? {
        guard isChecked else { return nil }
        var parts: [String] = []
        if possiblySoftCount > 0 {
            parts.append(String(localized: "\(possiblySoftCount) possibly soft"))
        }
        let noSubject = frames.values.count { $0.label == .noSubject }
        if noSubject > 0 {
            parts.append(String(localized: "\(noSubject) with no subject"))
        }
        let offSubject = frames.values.count { $0.landing == .offSubject }
        if offSubject > 0 {
            parts.append(String(localized: "\(offSubject) off subject"))
        }
        guard !parts.isEmpty else { return (String(localized: "Soft frames checked"), false) }
        return (parts.joined(separator: " · "), true)
    }

    /// The numbers behind *Sharpest* and the Sharpness order. A checked burst uses the check.
    /// In a burst that is soft throughout, the sharpest frame is also possibly soft.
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
    /// Where the focus point landed; nil when it could not be compared with a subject.
    let focus: String?
    let isFocusOffSubject: Bool

    static let focusHelp = String(localized: "The camera’s focus point compared with the animals found in this frame. It says where the camera focused, not that focus succeeded.")

    init(frame: SoftFrameCheck.Frame) {
        isPossiblySoft = frame.label == .possiblySoft
        focus = frame.landing?.title(isSoft: isPossiblySoft)
        isFocusOffSubject = frame.landing == .offSubject
        let share = frame.burstRelative.formatted(.percent.precision(.fractionLength(0)))
        var parts = [frame.label.title]
        if frame.label == .possiblySoft, frame.headScore != nil {
            parts.append(String(localized: "little fine detail in the head"))
        }
        parts.append(String(localized: "\(share) of the burst’s sharpest"))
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

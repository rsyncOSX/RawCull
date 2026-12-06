//
//  SharpnessSortSections.swift
//  RawCull
//
//  Splits a sharpness-sorted grid into labelled runs so the flat grid can
//  mark where each burst (or each rank tier) starts.
//

import Foundation

/// One labelled run of consecutive frames in a sharpness-sorted grid.
nonisolated struct SharpnessSortSection: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Within-burst order: every frame of one burst.
        case burst(groupID: Int)
        /// Best-of-burst-first order: the frames with this rank in their burst (0 = sharpest).
        case rank(Int)
        /// Frames outside any burst.
        case singles
        /// Best-of-burst-first order: frames without a sharpness score.
        case unscored
    }

    let kind: Kind
    let files: [FileItem]

    /// The first frame's id: unique, because every frame is in exactly one section.
    var id: FileItem.ID {
        files.first?.id ?? UUID()
    }
}

nonisolated enum SharpnessSortSections {
    /// Splits `files`, already in the order `mode` produces, into consecutive
    /// runs. Returns an empty array when there is no burst grouping: then the
    /// grid has nothing to mark.
    static func sections(
        for files: [FileItem],
        mode: SharpnessSortMode,
        scores: [UUID: Float],
        burstGroupLookup: [UUID: Int],
    ) -> [SharpnessSortSection] {
        guard !burstGroupLookup.isEmpty, !files.isEmpty else { return [] }
        var sections: [SharpnessSortSection] = []
        var currentKind: SharpnessSortSection.Kind?
        var currentFiles: [FileItem] = []
        var seenPerBurst: [Int: Int] = [:]

        func flush() {
            if let currentKind, !currentFiles.isEmpty {
                sections.append(SharpnessSortSection(kind: currentKind, files: currentFiles))
            }
            currentFiles = []
        }

        for file in files {
            let group = burstGroupLookup[file.id]
            let isScored = scores[file.id].map(\.isFinite) ?? false
            let kind: SharpnessSortSection.Kind = switch mode {
            case .withinBurst:
                // Unscored frames sort to the end of their own burst; frames
                // outside a burst keep catalog order, scored or not.
                group.map { .burst(groupID: $0) } ?? .singles
            case .bestOfBurstFirst:
                if !isScored {
                    .unscored
                } else if let group {
                    .rank(seenPerBurst[group, default: 0])
                } else {
                    .singles
                }
            }
            if mode == .bestOfBurstFirst, isScored, let group {
                seenPerBurst[group, default: 0] += 1
            }
            if kind != currentKind {
                flush()
                currentKind = kind
            }
            currentFiles.append(file)
        }
        flush()
        return sections
    }

    /// The header text for `section`. `burstNumber` maps a burst group id to
    /// the number shown elsewhere in the app.
    static func title(for section: SharpnessSortSection, burstNumber: (Int) -> Int) -> String {
        switch section.kind {
        case let .burst(groupID):
            "Burst \(burstNumber(groupID))"
        case .rank(0):
            "Sharpest frame of each burst"
        case let .rank(rank):
            "\(ordinal(rank + 1)) sharpest of each burst"
        case .singles:
            "Not in a burst"
        case .unscored:
            "Not scored"
        }
    }

    private static func ordinal(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)."
    }
}

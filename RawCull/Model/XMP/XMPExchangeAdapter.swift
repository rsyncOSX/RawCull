//
//  XMPExchangeAdapter.swift
//  RawCull
//

import Foundation
import XMPSidecarKit

/// Translates between RawCull's rating values and XMP ratings. Qualified in
/// the RawCullXMP test app before being moved here unchanged.
///
/// | RawCull        | xmp:Rating export | xmp:Rating import | RawCull |
/// | -------------- | ----------------- | ----------------- | ------- |
/// | nil (unrated)  | 0 if cleared (1)  | 0 or missing      | nil     |
/// | -1 reject      | -1                | -1                | -1      |
/// | 0 keeper       | 1                 | 1                 | 0       |
/// | 2…5            | same              | 2…5               | same    |
///
/// (1) Written only when the file was rated at the last exchange and the
/// rating was then cleared in RawCull. Otherwise nil means no decision and
/// nothing is written.
nonisolated enum XMPExchangeAdapter {
    static func xmpRating(fromRawCull rating: Int?) -> XMPRating? {
        switch rating {
        case nil: nil
        case 0: XMPRating(1)
        case let value?: XMPRating(value)
        }
    }

    static func rawCullRating(fromXMP rating: XMPRating?) -> Int? {
        switch rating?.value {
        case nil, 0: nil
        case 1: 0
        case let value?: value
        }
    }

    /// The items to plan for, in the given order.
    static func items(fileNames: [String], ratings: [String: Int]) -> [XMPExchangeItem] {
        fileNames.map { XMPExchangeItem(fileName: $0, appRating: xmpRating(fromRawCull: ratings[$0])) }
    }

    /// The rating states to store from apply results, in the form of
    /// `CullingModel.applyRatingStates`: a value sets the rating, nil clears it.
    static func ratingStates(from results: [XMPApplyResult]) -> [String: Int?] {
        var states: [String: Int?] = [:]
        for result in results {
            if case let .importValue(rating) = result.outcome {
                states[result.fileName] = .some(rawCullRating(fromXMP: rating))
            }
        }
        return states
    }

    /// Export plan entries that need a decision before a copy may write
    /// sidecars without asking.
    static func blockingCopy(_ plan: XMPExchangePlan) -> [String] {
        plan.entries
            .filter { $0.action == .conflict || $0.action == .skipped(.sidecarNewer) }
            .map(\.fileName)
    }

    /// Files whose rating did not reach their sidecar, with the reason.
    static func writeFailures(in results: [XMPApplyResult]) -> [XMPSidecarWriteFailure] {
        results.compactMap { result in
            guard case let .failed(error) = result.outcome else { return nil }
            return XMPSidecarWriteFailure(fileName: result.fileName, message: error.localizedDescription)
        }
    }

    /// Short label for an imported rating in the result list.
    static func label(forRawCull rating: Int?) -> String {
        switch rating {
        case nil: "unrated"
        case -1: "rejected"
        case 0: "keeper"
        case let value?: String(repeating: "★", count: value)
        }
    }
}

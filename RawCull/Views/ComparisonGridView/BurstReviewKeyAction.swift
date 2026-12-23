import OSLog
import RawCullCore
import SwiftUI

nonisolated enum BurstReviewKeyAction: Equatable {
    case previousImage
    case nextImage
    case checkSoftFrames
    case nextPossiblySoft
    case keepTopFrame
    case saveForLater

    nonisolated static func resolve(characters: String?) -> BurstReviewKeyAction? {
        switch characters {
        case "p", "P": .previousImage
        case "n", "N": .nextImage
        case "c", "C": .checkSoftFrames
        case "v", "V": .nextPossiblySoft
        case "b", "B": .keepTopFrame
        case "l", "L": .saveForLater
        default: nil
        }
    }
}

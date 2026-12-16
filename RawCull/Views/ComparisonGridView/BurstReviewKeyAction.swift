import OSLog
import RawCullCore
import SwiftUI

nonisolated enum BurstReviewKeyAction: Equatable {
    case previousImage
    case nextImage
    case checkSoftFrames
    case nextPossiblySoft

    nonisolated static func resolve(characters: String?) -> BurstReviewKeyAction? {
        switch characters {
        case "p", "P": .previousImage
        case "n", "N": .nextImage
        case "c", "C": .checkSoftFrames
        case "v", "V": .nextPossiblySoft
        default: nil
        }
    }
}

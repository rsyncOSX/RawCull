import OSLog
import RawCullCore
import SwiftUI

nonisolated enum BurstReviewKeyAction: Equatable {
    case previousImage
    case nextImage

    nonisolated static func resolve(characters: String?) -> BurstReviewKeyAction? {
        switch characters {
        case "p", "P": .previousImage
        case "n", "N": .nextImage
        default: nil
        }
    }
}

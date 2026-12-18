import Foundation
import Observation

/// A page of RawCull Help. The wording follows the user documentation on rawcull.netlify.app.
enum HelpTopic: String, CaseIterable, Identifiable {
    case models
    case sharpness
    case burstGroups
    case burstReview
    case search
    case aiReview

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .models: String(localized: "AI Models")
        case .sharpness: String(localized: "Sharpness and Similarity")
        case .burstGroups: String(localized: "Burst Groups and Checks")
        case .burstReview: String(localized: "Reviewing a Burst")
        case .search: String(localized: "Semantic Search")
        case .aiReview: String(localized: "AI Review")
        }
    }

    var systemImage: String {
        switch self {
        case .models: "cpu"
        case .sharpness: "scope"
        case .burstGroups: "square.stack.3d.up"
        case .burstReview: "rectangle.on.rectangle"
        case .search: "text.magnifyingglass"
        case .aiReview: "sparkles.rectangle.stack"
        }
    }

    /// The page of the online user guide with more detail.
    var guideURL: URL? {
        let page = switch self {
        case .models, .aiReview: "ai"
        case .sharpness: "sharpness"
        case .burstGroups, .burstReview, .search: "similarity"
        }
        return URL(string: "https://rawcull.netlify.app/docs/\(page)/")
    }
}

/// What the main window shows, as far as Help cares.
struct HelpContext: Equatable {
    var mode: MainViewMode = .loupe
    var isBurstOpen = false
    var isSearching = false
    var showsAIAssessment = false

    var topic: HelpTopic {
        if showsAIAssessment { return .burstGroups }
        return switch mode {
        case .loupe, .grid, .ratedGrid: .sharpness
        case .similarityGrid: isSearching ? .search : .burstGroups
        case .comparisonGrid: isBurstOpen ? .burstReview : .sharpness
        case .combinedReview: .aiReview
        }
    }
}

/// Which topic the Help window shows: the one for the current view, until the user chooses another.
@Observable @MainActor
final class HelpNavigation {
    static let windowID = "help-window"

    private(set) var chosenTopic: HelpTopic?

    var followsCurrentView: Bool {
        chosenTopic == nil
    }

    func topic(for context: HelpContext) -> HelpTopic {
        chosenTopic ?? context.topic
    }

    func choose(_ topic: HelpTopic) {
        chosenTopic = topic
    }

    func followCurrentView() {
        chosenTopic = nil
    }
}

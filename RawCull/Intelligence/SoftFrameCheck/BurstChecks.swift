import Foundation
import RawCullCore

/// What the Burst checks panel says about each check, and what its button runs.
struct BurstChecks: Equatable {
    /// The state a check's tag shows.
    enum Status: Equatable {
        case notRun
        case includedInScoring
        case notIncludedInScoring
        /// Being scored now, as part of catalog scoring.
        case scoring
        case willRun
        /// The next run deletes this many AI comments before it writes new ones.
        case willReplace(Int)
        case runsNext
        /// The current burst, or nil while the model loads.
        case running(burst: Int?, of: Int)
        case doneWithScoring
        case donePhotos(Int, of: Int)
        case doneBursts(Int, of: Int)
        case needsSAM3
        case unavailable

        var text: String {
            switch self {
            case .notRun: String(localized: "Not run")
            case .includedInScoring: String(localized: "Included in scoring")
            case .notIncludedInScoring: String(localized: "Not included in scoring")
            case .scoring: String(localized: "Scoring now")
            case .willRun: String(localized: "Will run")
            case .willReplace(1): String(localized: "Replaces 1 comment")
            case let .willReplace(count): String(localized: "Replaces \(count) comments")
            case .runsNext: String(localized: "Runs next")
            case .running(nil, _): String(localized: "Starting…")
            case let .running(burst?, total): String(localized: "Running · burst \(burst) of \(total)")
            case .doneWithScoring: String(localized: "Done with scoring")
            case let .donePhotos(done, total):
                done == total ? String(localized: "Done · \(done) photos") : String(localized: "\(done) of \(total) photos")
            case let .doneBursts(done, total): String(localized: "Done · \(done) of \(total) bursts")
            case .needsSAM3: String(localized: "Needs SAM 3")
            case .unavailable: String(localized: "Not available")
            }
        }

        var isDone: Bool {
            switch self {
            case .doneWithScoring, .doneBursts: true
            case let .donePhotos(done, total): done == total
            default: false
            }
        }

        var isRunning: Bool {
            switch self {
            case .scoring, .running: true
            default: false
            }
        }
    }

    /// Whether a check measures only inside the subject's outline.
    enum Outline: Equatable {
        case on
        case off
        /// The check needs the outline, whatever the scoring setting says.
        case always
        case notUsed

        var text: String {
            switch self {
            case .on: String(localized: "Subject Outline: on")
            case .off: String(localized: "Subject Outline: off")
            case .always: String(localized: "Subject Outline: always")
            case .notUsed: String(localized: "Subject Outline: not used")
            }
        }

        var usesOutline: Bool {
            self == .on || self == .always
        }
    }

    enum Run: Equatable {
        case none
        case softFrames(burst: Int?, of: Int)
        /// The soft-frame check inside an AI run; AI comments follow.
        case softFramesThenAI(burst: Int?, of: Int)
        case aiComments(burst: Int?, of: Int)
    }

    /// Everything the panel depends on, so the rules can be tested without a catalog.
    struct Input: Equatable {
        var photoCount = 0
        var scoredPhotos = 0
        var isScoring = false
        /// Subject Outline is on and SAM 3 can be used.
        var scoringIncludesSoftFrames = false
        var scoresIncludeSoftFrames = false
        var resultsAreAvailable = false
        var isSAM3Missing = false
        var isAIUnavailable = false
        var burstCount = 0
        /// Bursts checked for soft frames, reviewed ones included.
        var softCheckedBursts = 0
        /// Open bursts still to check in the chosen scope, and in every burst.
        var softBurstsLeft = 0
        var softBurstsLeftInAll = 0
        /// Photos Qwen would assess in the chosen scope.
        var aiPhotos = 0
        var aiAssessedBursts = 0
        /// Comments a new AI run deletes, also those about earlier burst lists.
        var aiCommentCount = 0
        var wantsSoftFrames = true
        var wantsAIComments = true
        var run = Run.none
    }

    let sharpness: Status
    /// How the present scores were made, or how the run in progress or the next one makes them.
    let sharpnessOutline: Outline
    let softFrames: Status
    let aiComments: Status
    /// Whether the row offers a toggle.
    let offersSoftFrames: Bool
    let offersAIComments: Bool
    let runsSoftFrames: Bool
    let runsAIComments: Bool

    init(_ input: Input) {
        let isReady = input.resultsAreAvailable && !input.isScoring && input.run == .none
        offersSoftFrames = isReady && !input.isSAM3Missing && input.softBurstsLeftInAll > 0
        offersAIComments = isReady && !input.isAIUnavailable && input.burstCount > 0
        runsSoftFrames = offersSoftFrames && input.wantsSoftFrames && input.softBurstsLeft > 0
        runsAIComments = offersAIComments && input.wantsAIComments && input.aiPhotos > 0

        sharpness = input.isScoring ? .scoring
            : input.scoredPhotos > 0 ? .donePhotos(input.scoredPhotos, of: input.photoCount) : .notRun
        let usesOutline = input.isScoring || input.scoredPhotos == 0
            ? input.scoringIncludesSoftFrames : input.scoresIncludeSoftFrames
        sharpnessOutline = usesOutline ? .on : .off
        softFrames = Self.softFrames(input, runs: runsSoftFrames)
        aiComments = Self.aiComments(input, runs: runsAIComments)
    }

    private static func softFrames(_ input: Input, runs: Bool) -> Status {
        switch input.run {
        case let .softFrames(burst, total), let .softFramesThenAI(burst, total): return .running(burst: burst, of: total)
        case .none, .aiComments: break
        }
        if input.isScoring || !input.resultsAreAvailable {
            return input.scoringIncludesSoftFrames ? .includedInScoring : .notIncludedInScoring
        }
        if runs { return .willRun }
        if input.softCheckedBursts > 0 {
            return input.scoresIncludeSoftFrames && input.softCheckedBursts == input.burstCount
                ? .doneWithScoring : .doneBursts(input.softCheckedBursts, of: input.burstCount)
        }
        return input.isSAM3Missing ? .needsSAM3 : .notRun
    }

    private static func aiComments(_ input: Input, runs: Bool) -> Status {
        switch input.run {
        case let .aiComments(burst, total): return .running(burst: burst, of: total)
        case .softFramesThenAI: return .runsNext
        case .none, .softFrames: break
        }
        if input.isAIUnavailable { return .unavailable }
        if input.isScoring || !input.resultsAreAvailable { return .notIncludedInScoring }
        if runs { return input.aiCommentCount > 0 ? .willReplace(input.aiCommentCount) : .willRun }
        return input.aiAssessedBursts > 0 ? .doneBursts(input.aiAssessedBursts, of: input.burstCount) : .notRun
    }

    // MARK: Consequences

    /// What each check changes, shown before the user chooses it.
    static let sharpnessEffect = String(localized: "Affects the suggested frame in each burst.")
    static let softFramesEffect = String(localized: "Only adds marks. The suggested frame stays the same.")

    var aiCommentsEffect: String {
        if case .willReplace = aiComments {
            return String(localized: "Deletes all present AI comments first. New ones are kept until you quit RawCull.")
        }
        return String(localized: "The suggested frame stays the same. Comments are kept until you quit RawCull.")
    }

    /// Names exactly what the button starts.
    var runTitle: String {
        switch (runsSoftFrames, runsAIComments) {
        case (true, true): String(localized: "Run Soft Frames and AI Comments")
        case (true, false): String(localized: "Run Soft Frames")
        case (false, true): String(localized: "Run AI Comments")
        case (false, false): String(localized: "Run Checks")
        }
    }
}

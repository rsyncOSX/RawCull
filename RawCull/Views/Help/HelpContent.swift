import Foundation

/// What does the work behind a control.
enum HelpModel: Hashable {
    case clip
    case sam3
    case qwen
    /// Built into macOS, so it needs no download.
    case vision
    /// RawCull's own measurement, without a model.
    case rawCull

    var name: String {
        switch self {
        case .clip: "DataComp CLIP"
        case .sam3: "SAM 3"
        case .qwen: "Qwen3-VL"
        case .vision: "Apple Vision"
        case .rawCull: String(localized: "No AI model")
        }
    }
}

/// The settings and installed models on this Mac that decide which model a control uses.
struct HelpModelState: Equatable {
    enum Availability: Equatable {
        case available
        case checking
        case missing
    }

    var clip = Availability.missing
    var sam3 = Availability.missing
    var qwen = Availability.missing
    /// What image similarity uses now.
    var similarityUsesCLIP = false
    /// What the next sharpness scoring does.
    var scoresInsideOutline = false
    var hasMemoryForQwen = true
    var checksEyesWithQwen = true

    func availability(of model: HelpModel) -> Availability {
        switch model {
        case .clip: clip
        case .sam3: sam3
        case .qwen: hasMemoryForQwen ? qwen : .missing
        case .vision, .rawCull: .available
        }
    }

    /// Answers "which model does similarity use?" for this Mac.
    var similarityText: String {
        if similarityUsesCLIP {
            return String(localized: "Similarity uses DataComp CLIP on this Mac.")
        }
        switch clip {
        case .checking:
            return String(localized: "RawCull is checking the CLIP model. Until it is ready, similarity uses Apple Vision.")
        case .available:
            return String(localized: "Similarity uses Apple Vision, because “Use selected CLIP model for similarity” is off in Settings → AI.")
        case .missing:
            return String(localized: "Similarity uses Apple Vision, because DataComp CLIP is not installed.")
        }
    }

    var sharpnessText: String {
        scoresInsideOutline
            ? String(localized: "The next scoring uses SAM 3, because Subject Outline is on.")
            : String(localized: "The next scoring uses the standard score, without SAM 3.")
    }
}

/// One button, option or check, and the models it uses.
struct HelpEntry: Identifiable {
    let title: String
    let text: String
    var models: [HelpModel] = []
    /// What happens without the models.
    var fallback: String?

    var id: String {
        title
    }
}

struct HelpSection: Identifiable {
    let title: String
    let entries: [HelpEntry]

    var id: String {
        title
    }
}

struct HelpPage {
    let summary: String
    /// What applies on this Mac now.
    var now: [String] = []
    let sections: [HelpSection]
}

extension HelpTopic {
    func page(_ state: HelpModelState) -> HelpPage {
        switch self {
        case .models: .models(state)
        case .sharpness: .sharpness(state)
        case .burstGroups: .burstGroups(state)
        case .burstReview: .burstReview(state)
        case .search: .search(state)
        case .aiReview: .aiReview(state)
        }
    }
}

// MARK: - Pages

private extension HelpPage {
    static func models(_ state: HelpModelState) -> HelpPage {
        HelpPage(
            summary: String(localized: "RawCull uses AI to group similar shots, find photos from a text description, and help you review a shortlist. The models process photos locally on your Mac. You decide which frames to keep. Install the models with Download AI Models in Settings → AI; all three are optional."),
            now: [state.similarityText, state.sharpnessText],
            sections: [
                HelpSection(title: String(localized: "Models you can install"), entries: [
                    HelpEntry(
                        title: String(localized: "Compares photos and words"),
                        text: String(localized: "Turns each photo into a numeric fingerprint of its visual content. RawCull compares the fingerprints to find similar photos and group bursts, and compares them with your words in Semantic Search."),
                        models: [.clip],
                        fallback: String(localized: "Apple Vision finds similar photos and groups bursts. Semantic Search is not available."),
                    ),
                    HelpEntry(
                        title: String(localized: "Finds the subject’s outline"),
                        text: String(localized: "Creates a mask of the subject. RawCull measures sharpness inside it, so sharp detail in the background doesn’t count."),
                        models: [.sam3],
                        fallback: String(localized: "Sharpness uses the standard score. Soft frames and Focus check are not available."),
                    ),
                    HelpEntry(
                        title: String(localized: "Describes a photo in words"),
                        text: String(localized: "Looks at a photo preview and comments on composition, exposure and how clearly the subject is visible. It can be wrong, so use it alongside your own inspection. Needs at least 16 GB of memory; 32 GB is recommended."),
                        models: [.qwen],
                        fallback: String(localized: "AI comments, Describe and Full are not available."),
                    ),
                ]),
                HelpSection(title: String(localized: "Always available"), entries: [
                    HelpEntry(
                        title: String(localized: "Built into macOS"),
                        text: String(localized: "Finds the main subject and labels it during sharpness scoring, finds faces and eyes in close-ups, and compares photos when CLIP is not used. Nothing to install."),
                        models: [.vision],
                    ),
                ]),
            ],
        )
    }

    static func sharpness(_ state: HelpModelState) -> HelpPage {
        HelpPage(
            summary: String(localized: "Grid view has the Score Sharpness and Find Similar buttons. Sharpness helps you decide which frame in a burst to keep. Similarity finds photos that look like the selected one."),
            now: [state.similarityText, state.sharpnessText],
            sections: [
                HelpSection(title: String(localized: "Score Sharpness"), entries: [
                    HelpEntry(
                        title: String(localized: "Standard score"),
                        text: String(localized: "Measures fine detail around the camera’s autofocus point, or around the subject Apple Vision detects when there is no autofocus point. Vision can also label the subject, such as bird or animal. Compare scores only within the same burst."),
                        models: [.vision],
                    ),
                    HelpEntry(
                        title: String(localized: "With Subject Outline"),
                        text: String(localized: "Turn on “Measure only inside the bird or animal” in Scoring Parameters, then choose Re-score. Better for small subjects and sharp backgrounds, but takes about 2–3 seconds per photo."),
                        models: [.sam3],
                        fallback: String(localized: "The whole run uses the standard score, and a Standard scores notice says why."),
                    ),
                ]),
                HelpSection(title: String(localized: "Find Similar"), entries: [
                    HelpEntry(
                        title: String(localized: "With CLIP"),
                        text: String(localized: "Sorts the photos by how much they look like the selected one. The recommended choice, which also prepares the catalog for Semantic Search. The first time, RawCull indexes the photos. The button shows the model in use."),
                        models: [.clip],
                    ),
                    HelpEntry(
                        title: String(localized: "Without CLIP"),
                        text: String(localized: "Works the same way with Apple Vision’s image comparison. Used when CLIP is not installed, or is turned off in Settings → AI."),
                        models: [.vision],
                    ),
                ]),
            ],
        )
    }

    static func burstGroups(_ state: HelpModelState) -> HelpPage {
        HelpPage(
            summary: String(localized: "Burst Groups groups similar frames and suggests a frame in each burst. Burst checks then shows which checks the bursts have had and runs the ones you choose. No check changes your ratings."),
            now: [state.similarityText, state.sharpnessText],
            sections: [
                HelpSection(title: String(localized: "Find Burst Groups"), entries: [
                    HelpEntry(
                        title: String(localized: "Grouping"),
                        text: String(localized: "Scores sharpness, then combines how alike the photos look with the order they were taken. A lower Similarity slider groups only very similar photos."),
                        models: [state.similarityUsesCLIP ? .clip : .vision],
                    ),
                ]),
                HelpSection(title: String(localized: "Burst checks"), entries: [
                    HelpEntry(
                        title: String(localized: "Sharpness ranking"),
                        text: String(localized: "Comes from sharpness scoring and affects the suggested frame. With Subject Outline on, scoring measures only inside the bird or animal with SAM 3."),
                        models: [state.scoresInsideOutline ? .sam3 : .vision],
                    ),
                    HelpEntry(
                        title: String(localized: "Soft frames"),
                        text: String(localized: "Measures inside the outline of the bird or animal and marks frames that are much softer than their burst’s sharpest. The suggested frame stays the same. Takes about 2–3 seconds per photo, and is already done when scoring used Subject Outline."),
                        models: [.sam3],
                        fallback: String(localized: "The check shows “Needs SAM 3” and can’t run."),
                    ),
                    HelpEntry(
                        title: String(localized: "AI comments"),
                        text: String(localized: "Qwen looks at the whole photo, and scores and describes the best two frames in each burst. The suggested frame stays the same. Comments are saved on this Mac, and a new run deletes this catalog’s earlier ones first. Choose View Results to read them."),
                        models: [.qwen],
                        fallback: String(localized: "AI comments can’t run."),
                    ),
                ]),
                HelpSection(title: String(localized: "Bursts to check"), entries: [
                    HelpEntry(
                        title: String(localized: "All bursts"),
                        text: String(localized: "Runs the checks you turned on for every burst you haven’t reviewed."),
                    ),
                    HelpEntry(
                        title: String(localized: "Only close calls"),
                        text: String(localized: "Runs them only where the ranking is unsure between two frames. This is faster. It uses the same models."),
                    ),
                ]),
            ],
        )
    }

    static func burstReview(_ state: HelpModelState) -> HelpPage {
        HelpPage(
            summary: String(localized: "Compare the frames in one burst and rate them. The badges describe measured sharpness, not which photo is best. Pose, light and timing are yours to judge."),
            now: state.qwen == .available && state.hasMemoryForQwen && !state.checksEyesWithQwen
                ? [String(localized: "Eyes are checked without Qwen, because “Check eyes with Qwen” is off in Settings → AI.")] : [],
            sections: [
                HelpSection(title: String(localized: "Order"), entries: [
                    HelpEntry(
                        title: String(localized: "Ranking and Sharpness"),
                        text: String(localized: "Ranking also weighs focus point, subject and exposure. Sharpness uses the sharpness score, or the soft-frame check in a checked burst. Switching between them runs no model."),
                        models: [.rawCull],
                    ),
                    HelpEntry(
                        title: String(localized: "Apply People Ranking"),
                        text: String(localized: "For bursts with the same people in every frame. Vision finds the faces, RawCull compares their detail, and frames with closed eyes move last. Qwen helps decide whether eyes are closed."),
                        models: [.vision, .qwen],
                        fallback: String(localized: "Without Qwen, the eye contours from Vision decide alone."),
                    ),
                ]),
                HelpSection(title: String(localized: "Checks"), entries: [
                    HelpEntry(
                        title: String(localized: "Check for Soft Frames (C)"),
                        text: String(localized: "Checks this burst inside the outline of the bird or animal. Press V for the next possibly soft frame. It can miss soft frames and mark a sharp one, so look before you decide."),
                        models: [.sam3],
                        fallback: String(localized: "The button explains how to install SAM 3."),
                    ),
                    HelpEntry(
                        title: String(localized: "Close-ups"),
                        text: String(localized: "Compares magnified crops around the autofocus point, a detected face or an area you choose. Vision finds human faces and animal heads; Qwen helps tell open eyes from closed ones."),
                        models: [.vision, .qwen],
                        fallback: String(localized: "Without Qwen, the eye contours from Vision decide alone."),
                    ),
                    HelpEntry(
                        title: String(localized: "View AI Assessment"),
                        text: String(localized: "Opens the saved AI comments for this burst. It appears after you run AI comments in Burst checks."),
                        models: [.qwen],
                    ),
                ]),
            ],
        )
    }

    static func search(_: HelpModelState) -> HelpPage {
        HelpPage(
            summary: String(localized: "Find photos from a short English description, such as “bird in flight” or “backlit portrait”. RawCull shows the closest matches first. Open the results to check how well they fit your search."),
            sections: [
                HelpSection(title: String(localized: "Search"), entries: [
                    HelpEntry(
                        title: String(localized: "Search with words"),
                        text: String(localized: "CLIP compares your words with the index of each photo. Photos that are not indexed are left out of the results."),
                        models: [.clip],
                        fallback: String(localized: "Search is not available. Apple Vision can compare photos with each other, but not with words."),
                    ),
                    HelpEntry(
                        title: String(localized: "Index Similarity"),
                        text: String(localized: "Prepares photos for search. Turn on “Use selected CLIP model for similarity” in Settings → AI first. The same index groups bursts, so finding burst groups with CLIP also prepares the search."),
                        models: [.clip],
                    ),
                ]),
            ],
        )
    }

    static func aiReview(_: HelpModelState) -> HelpPage {
        HelpPage(
            summary: String(localized: "Take a closer look at 1–8 selected or tagged photos. Choose a review type, then tag, rate or mark the photos as reviewed from the results. A review never changes a rating by itself."),
            sections: [
                HelpSection(title: String(localized: "Review type"), entries: [
                    HelpEntry(
                        title: String(localized: "Focus check"),
                        text: String(localized: "Use it to find out whether the subject looks sharp. SAM 3 isolates the subject, RawCull measures the focus, and CLIP compares the photo with your criteria when it is installed."),
                        models: [.sam3, .clip],
                        fallback: String(localized: "SAM 3 is required. CLIP is optional."),
                    ),
                    HelpEntry(
                        title: String(localized: "Describe"),
                        text: String(localized: "Use it for a written overview. Qwen looks at the whole preview once per photo."),
                        models: [.qwen],
                        fallback: String(localized: "Describe can’t run."),
                    ),
                    HelpEntry(
                        title: String(localized: "Full"),
                        text: String(localized: "Use it for a few hard-to-choose frames. Combines Qwen’s overview with subject masks, focus measurements and close crops, then writes a report. It takes the most time and memory."),
                        models: [.qwen, .sam3, .clip],
                        fallback: String(localized: "Qwen is required. Without SAM 3 or CLIP, the review has less evidence."),
                    ),
                ]),
            ],
        )
    }
}

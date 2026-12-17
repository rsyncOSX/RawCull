import Foundation

/// One entry in the opening view's summary of scoring settings and AI models.
struct OpeningSummaryRow: Equatable, Identifiable {
    enum State: Equatable {
        case plain, installed, notInstalled, checking, problem
    }

    let title: String
    let detail: String
    let status: String
    var state = State.plain

    var id: String {
        title
    }
}

enum OpeningSummary {
    /// What the scoring settings give and what they cost. Settings at their default are left
    /// out; with only defaults, one row says so.
    static func scoring(
        usesOutline: Bool,
        sam3: RawCullAICapabilityStatus,
        source: SharpnessScoringSource,
        quality: SharpnessScoringQuality,
        pixelSize: Int,
    ) -> [OpeningSummaryRow] {
        // The outline score replaces the standard one, so the other settings only cost time.
        let outlineScores = usesOutline && sam3.canRun
        func benefit(_ text: String) -> String {
            outlineScores ? String(localized: "Doesn’t change the outline score") : text
        }

        var rows: [OpeningSummaryRow] = []
        if usesOutline {
            rows.append(OpeningSummaryRow(
                title: String(localized: "Subject Outline"),
                detail: String(localized: "Measures sharpness inside the subject"),
                status: outlineScores ? String(localized: "2–3 s per photo") : String(localized: "Needs SAM 3"),
                state: outlineScores ? .plain : .problem,
            ))
        }
        if source == .rawDemosaic {
            rows.append(OpeningSummaryRow(
                title: source.title,
                detail: benefit(String(localized: "Reads the RAW data for final checks")),
                status: String(localized: "Takes much longer"),
            ))
        }
        if quality != .fast {
            rows.append(OpeningSummaryRow(
                title: quality.title,
                detail: benefit(String(localized: "Ranks small subjects by fine detail")),
                status: String(localized: "Takes longer"),
            ))
        }
        if pixelSize > SharpnessScoringSizeOption.minimumPixelSize {
            rows.append(OpeningSummaryRow(
                title: String(localized: "\(String(pixelSize)) px Thumbnails"),
                detail: benefit(String(localized: "More accurate, above all at high ISO")),
                status: String(localized: "Takes longer"),
            ))
        }
        guard rows.isEmpty else { return rows }
        return [OpeningSummaryRow(
            title: quality.title,
            detail: String(localized: "Suited to everyday culling"),
            status: String(localized: "Quickest"),
        )]
    }

    /// The models RawCull offers in Settings, with what each one is for.
    static func models(
        capabilities: RawCullAICapabilities, qwen: RawCullAICapabilityStatus,
    ) -> [OpeningSummaryRow] {
        RawCullAIModelInclusion.segmentationModels.map { model in
            modelRow(
                model.displayName,
                purpose: String(localized: "Outlines subjects for focus checks"),
                status: capabilities.segmentationModelStatus(for: model),
            )
        } + RawCullAIModelInclusion.clipModels.map { model in
            modelRow(
                "\(model.displayName) CLIP",
                purpose: String(localized: "Finds similar photos and searches by text"),
                status: capabilities.clipModelStatus(for: model),
            )
        } + [modelRow("Qwen3-VL", purpose: String(localized: "Describes photos and checks eyes"), status: qwen)]
    }

    private static func modelRow(
        _ name: String, purpose: String, status: RawCullAICapabilityStatus,
    ) -> OpeningSummaryRow {
        let (text, state): (String, OpeningSummaryRow.State) = switch status {
        case .checking: (String(localized: "Checking…"), .checking)
        case .available: (String(localized: "Installed"), .installed)
        case .missing: (String(localized: "Not Installed"), .notInstalled)
        case .invalid, .unavailable: (String(localized: "Needs Attention"), .problem)
        }
        return OpeningSummaryRow(title: name, detail: purpose, status: text, state: state)
    }
}

private extension RawCullAICapabilityStatus {
    /// Still being checked counts as runnable, so the summary doesn't warn at every launch.
    var canRun: Bool {
        switch self {
        case .available, .checking: true
        case .missing, .invalid, .unavailable: false
        }
    }
}

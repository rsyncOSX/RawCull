import RawCullCore
import SwiftUI

struct AIAssessmentComparison: View {
    let entry: AIAssessmentEntry
    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(RatingsModel.self) private var ratings
    @Environment(BurstWorkflowController.self) private var burstWorkflow
    @Environment(CullingController.self) private var culling
    @Environment(SharpnessScoringModel.self) private var sharpnessModel
    @Environment(SoftFrameCheck.self) private var softFrameCheck: SoftFrameCheck?
    @Environment(RawCullSimilarityFeature.self) private var similarityFeature
    @Environment(AIAssessmentNavigation.self) private var assessmentNavigation: AIAssessmentNavigation?
    @AppStorage(BurstMapSettings.showsMapKey) private var showsBurstMap = true
    @State private var showsBurstOverview = false
    let access: RawCullCatalogGrant?
    let accessChecked: Bool
    var initialPair: (recommended: String, sharpest: String)?
    let onMarkedReviewed: () -> Void

    @State private var leftID: String?
    @State private var rightID: String?
    @State private var usesInitialPair = true
    @State private var linked = true
    @State private var leftViewport = ComparisonViewportInteractionState()
    @State private var rightViewport = ComparisonViewportInteractionState()
    @State private var activeSide = AIAssessmentSide.left
    @State private var isUpdatingReview = false
    @FocusState private var hasKeyboardFocus: Bool

    var body: some View {
        let softFrames = softFrames
        let sharpestID = sharpestFrameID(softFrames: softFrames)
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12, pinnedViews: [.sectionHeaders]) {
                        AIAssessmentComparisonHeader(
                            entry: entry, burstPosition: burstPosition, linked: $linked, isReviewed: verifiedGroupID.map {
                                burstWorkflow.burstGroupReviewState(groupID: $0) == .reviewed
                            }, isUpdatingReview: isUpdatingReview, toggleReviewed: toggleReviewed,
                        )
                        Section {
                            HStack(alignment: .top, spacing: 12) {
                                pane(for: leftFrame, side: .left, height: max(180, geometry.size.height * 0.48))
                                if let rightFrame {
                                    pane(for: rightFrame, side: .right, height: max(180, geometry.size.height * 0.48))
                                }
                            }
                        } header: {
                            HStack(alignment: .top, spacing: 12) {
                                AIAssessmentFrameHeader(
                                    frame: leftFrame, role: role(for: leftFrame?.id),
                                    softFrame: evidence(for: leftFrame, in: softFrames),
                                )
                                if let rightFrame {
                                    AIAssessmentFrameHeader(
                                        frame: rightFrame, role: role(for: rightFrame.id),
                                        softFrame: evidence(for: rightFrame, in: softFrames),
                                    )
                                }
                            }
                            .padding(.vertical, 6)
                            .background(.windowBackground)
                        }
                    }
                    .padding(20)
                }
                .overlay(alignment: .bottom) {
                    if showsBurstOverview, showsBurstMap, let currentGroupID = verifiedGroupID {
                        BurstMapOverview(
                            items: burstMapItems, currentID: currentGroupID, mode: .assessments,
                            select: openAssessment, close: { showsBurstOverview = false },
                        )
                    }
                }

                Text("Click an image to activate it · R burst list · P/N assessment · +/− zoom · 2–5 rate · 0 pick · X reject")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(8)
                Divider()

                let currentGroupID = verifiedGroupID
                BurstFramePicksBar(picks: framePicks(sharpestID: sharpestID), showsTrailing: showsBurstMap && currentGroupID != nil) {
                    BurstMapBar(
                        items: burstMapItems, currentID: currentGroupID, mode: .assessments,
                        select: openAssessment, showsOverview: $showsBurstOverview,
                    )
                }
                AIAssessmentFilmstrip(
                    frames: entry.frames, leftID: leftFrame?.id, rightID: rightFrame?.id,
                    suggestedID: entry.recommendation,
                    isDeferred: currentGroupID.map { burstWorkflow.burstGroupReviewState(groupID: $0) == .deferred } ?? false,
                    marks: frameMarks(sharpestID: sharpestID, softFrames: softFrames),
                    access: access, liveFile: liveFile, select: select, reset: resetPair, canReset: leftID != nil || rightID != nil || activeInitialPair != nil,
                )
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($hasKeyboardFocus)
        .defaultFocus($hasKeyboardFocus, true)
        .onAppear { hasKeyboardFocus = true }
        .task(id: SoftFrameRestoreID(files: liveBurst?.map(\.url) ?? [], model: softFrameCheck?.modelIdentity)) {
            guard let liveBurst else { return }
            await softFrameCheck?.restore(liveBurst)
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "+-012345xXtT")) { press in
            guard !ReviewKeyboardScope.controlOwnsKeys(NSApp.keyWindow?.firstResponder), access != nil,
                  press.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            if case let .rating(value) = ZoomOverlayKeyAction.resolve(
                characters: press.characters, keyCode: 0, navigationAxis: .horizontal,
            ) {
                guard let frame = activeSide == .left ? leftFrame : rightFrame,
                      let file = liveFile(frame), !hasDuplicateFilename(file) else { return .ignored }
                applyRating(value, to: frame)
                return .handled
            }
            return zoomKeyboardController.handle(ImageReviewKeyboardPolicy.action(for: press.characters))
        }
        .onChange(of: linked) {
            if !linked {
                rightViewport = leftViewport
            }
        }
    }

    private struct SoftFrameRestoreID: Equatable {
        let files: [URL]
        let model: String?
    }

    /// The burst's files in the order of `entry.frames`, when every frame is in the open catalog.
    private var liveBurst: [FileItem]? {
        let files = entry.frames.compactMap(liveFile)
        return files.count == entry.frames.count ? files : nil
    }

    /// The same soft-frame result Burst review shows.
    private var softFrames: BurstSoftFrames {
        liveBurst.map { BurstSoftFrames(burst: $0, check: softFrameCheck) } ?? BurstSoftFrames()
    }

    private func evidence(for frame: AIAssessmentEntry.Frame?, in softFrames: BurstSoftFrames) -> BurstSoftFrameEvidence? {
        frame.flatMap(liveFile).flatMap { softFrames.evidence(for: $0.id) }
    }

    /// Measured sharpness leader among the live frames, else the saved comparison pair's.
    private func sharpestFrameID(softFrames: BurstSoftFrames) -> String? {
        guard let liveBurst else { return initialPair?.sharpest }
        let id = BurstFrameMarks.sharpestID(in: liveBurst, scores: softFrames.sharpnessScores(standard: sharpnessModel.scores))
        return zip(entry.frames, liveBurst).first { $0.1.id == id }?.0.id
    }

    private func frameMarks(sharpestID: String?, softFrames: BurstSoftFrames) -> [String: BurstFrameMarks] {
        let top = entry.aiTopFrameID
        return Dictionary(uniqueKeysWithValues: entry.frames.map { frame in
            (frame.id, BurstFrameMarks(
                isSharpest: frame.id == sharpestID,
                aiScore: frame.aiScore,
                isAITop: frame.id == top,
                isPossiblySoft: liveFile(frame).map { softFrames.isPossiblySoft($0.id) } ?? false,
                hasNoSubject: liveFile(frame).map { softFrames.hasNoSubject($0.id) } ?? false,
                isFocusOffSubject: liveFile(frame).map { softFrames.isFocusOffSubject($0.id) } ?? false,
            ))
        })
    }

    private func framePicks(sharpestID: String?) -> [BurstFramePick] {
        let candidates: [(BurstFramePick.Kind, String?)] = [
            (.aiTop, entry.aiTopFrameID), (.suggested, entry.recommendation), (.sharpest, sharpestID)
        ]
        return candidates.compactMap { kind, id in
            guard let id, let frame = frame(id) else { return nil }
            return BurstFramePick(kind: kind, fileName: frame.name) {
                if id == leftFrame?.id {
                    activeSide = .left
                    hasKeyboardFocus = true
                } else if id == rightFrame?.id {
                    activeSide = .right
                    hasKeyboardFocus = true
                } else {
                    select(id, side: .right)
                }
            }
        }
    }

    private var activeInitialPair: (recommended: String, sharpest: String)? {
        usesInitialPair ? initialPair : nil
    }

    private var leftFrame: AIAssessmentEntry.Frame? {
        frame(leftID ?? activeInitialPair?.recommended ?? entry.recommendation ?? entry.alternate)
    }

    private var rightFrame: AIAssessmentEntry.Frame? {
        frame(rightID ?? activeInitialPair?.sharpest ?? (entry.recommendation == nil ? nil : entry.alternate))
    }

    private func frame(_ id: String?) -> AIAssessmentEntry.Frame? {
        entry.frames.first { $0.id == id }
    }

    private func pane(for frame: AIAssessmentEntry.Frame?, side: AIAssessmentSide, height: CGFloat) -> some View {
        let viewport = side == .left || linked ? $leftViewport : $rightViewport
        let file = frame.flatMap(liveFile)
        return AIAssessmentPane(
            frame: frame, rubric: entry.request.rubric, access: access,
            accessChecked: accessChecked, isTagged: file.map(decisions.isTagged),
            tagLockedByRating: file.map { !decisions.canToggleTag($0) } ?? false,
            hasDuplicateFilename: file.map { hasDuplicateFilename($0) } ?? false,
            toggleTag: {
                if let frame {
                    toggleTag(frame)
                }
            }, viewport: viewport, height: height,
            file: file, rating: file.map(decisions.rating) ?? .unrated,
            subjectLabel: file.flatMap { sharpnessModel.saliencyInfo[$0.id]?.subjectLabel },
            entryRecommendation: entry.recommendation, isActive: activeSide == side,
            activate: { activeSide = side; hasKeyboardFocus = true },
        )
        .frame(maxWidth: .infinity)
        .simultaneousGesture(TapGesture().onEnded {
            activeSide = side
            hasKeyboardFocus = true
        })
    }

    private var zoomKeyboardController: ImageZoomKeyboardController {
        let viewport = activeSide == .left || linked || rightFrame == nil ? $leftViewport : $rightViewport
        return ImageZoomKeyboardController(
            increaseZoom: { viewport.wrappedValue.zoomIn(resetOffsetWhenFitting: true) },
            decreaseZoom: { viewport.wrappedValue.zoomOut(resetOffsetWhenFitting: true) },
        )
    }

    private func role(for id: String?) -> LocalizedStringResource {
        if let id, id == initialPair?.sharpest {
            return "Sharpest measured"
        }
        if let id, id == entry.recommendation {
            return "Recommendation"
        }
        if let id, id == entry.alternate {
            return "Alternate"
        }
        return "Burst frame"
    }

    private func select(_ id: String, side: AIAssessmentSide) {
        activeSide = side
        hasKeyboardFocus = true
        switch side {
        case .left: leftID = id
        case .right: rightID = id
        }
    }

    private func resetPair() {
        usesInitialPair = false
        leftID = nil
        rightID = nil
        leftViewport.resetTransform()
        rightViewport.resetTransform()
    }

    private var liveCatalog: URL? {
        guard let access, let url = catalog.selectedSource?.url, !catalog.scanning,
              ratings.cullingModel.loadState == .ready, !ratings.cullingModel.isTerminationPending,
              url.standardizedFileURL == access.url.standardizedFileURL else { return nil }
        return url
    }

    private func liveFile(_ frame: AIAssessmentEntry.Frame) -> FileItem? {
        guard let liveCatalog else { return nil }
        return catalogFile(for: frame, in: liveCatalog)
    }

    /// The catalog file at the frame's location, if it is the same size and date
    /// as when assessed. Uses the catalog's URL index: the view calls this for
    /// every frame on every rebuild, and scanning standardized every file URL.
    private func catalogFile(for frame: AIAssessmentEntry.Frame, in liveCatalog: URL) -> FileItem? {
        guard let file = catalog.file(atStandardizedURL: liveCatalog.appendingPathComponent(frame.source.relativePath)),
              file.size == frame.source.size, file.dateModified == frame.source.modified else { return nil }
        return file
    }

    private var burstMapItems: [BurstMapItem] {
        BurstMapModel.items(
            burstWorkflow: burstWorkflow, burstGroups: similarityFeature.burstGroups,
            catalogFiles: catalog, catalog: liveCatalog,
            assessments: assessmentNavigation?.entries ?? [],
        )
    }

    private func openAssessment(_ item: BurstMapItem) {
        guard let id = item.assessmentID else { return }
        assessmentNavigation?.presentedID = id
    }

    /// The burst's position in the open catalog's burst list, the number Burst review shows.
    private var burstPosition: Int? {
        verifiedGroupID.flatMap { groupID in
            similarityFeature.burstGroups.firstIndex { $0.id == groupID }.map { $0 + 1 }
        }
    }

    private var verifiedGroupID: Int? {
        guard let liveCatalog else { return nil }
        let ids = entry.frames.compactMap { catalogFile(for: $0, in: liveCatalog)?.id }
        let membership = Set(ids)
        guard membership.count == entry.frames.count else { return nil }
        let matches = similarityFeature.burstGroups.filter {
            $0.fileIDs.count == membership.count && Set($0.fileIDs) == membership
        }
        guard matches.count == 1, let group = matches.first,
              burstWorkflow.burstGroupsInActiveCatalogScope.contains(where: {
                  $0.id == group.id && Set($0.fileIDs) == membership
              }) else { return nil }
        return group.id
    }

    private var decisions: ReviewDecisionActions {
        .init(catalog: catalog, ratings: ratings, culling: culling, burstWorkflow: burstWorkflow)
    }

    private func hasDuplicateFilename(_ file: FileItem) -> Bool {
        decisions.hasDuplicateFilename(file)
    }

    private func applyRating(_ rating: Int, to frame: AIAssessmentEntry.Frame) {
        Task {
            guard await entry.isAvailable(), let catalog = liveCatalog, let file = liveFile(frame),
                  let verified = try? frame.source.resolve(in: catalog),
                  verified == file.url.resolvingSymlinksInPath().standardizedFileURL,
                  !hasDuplicateFilename(file) else { return }
            decisions.rate(file, rating)
        }
    }

    private func toggleTag(_ frame: AIAssessmentEntry.Frame) {
        Task {
            guard await entry.isAvailable(), let catalog = liveCatalog, let file = liveFile(frame),
                  let verified = try? frame.source.resolve(in: catalog),
                  verified == file.url.resolvingSymlinksInPath().standardizedFileURL,
                  !hasDuplicateFilename(file) else { return }
            decisions.toggleTag(file, in: catalog)
        }
    }

    private func toggleReviewed() {
        guard !isUpdatingReview else { return }
        isUpdatingReview = true
        Task {
            defer { isUpdatingReview = false }
            guard await entry.isAvailable(), let catalog = liveCatalog, let group = verifiedGroupID,
                  entry.frames.allSatisfy({ (try? $0.source.resolve(in: catalog)) != nil }) else { return }
            if decisions.toggleReviewed(groupID: group) {
                onMarkedReviewed()
            }
        }
    }
}

enum AIAssessmentSide {
    case left, right
}

private struct AIAssessmentComparisonHeader: View {
    let entry: AIAssessmentEntry
    let burstPosition: Int?
    @Binding var linked: Bool
    let isReviewed: Bool?
    let isUpdatingReview: Bool
    let toggleReviewed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ReviewTitleBlock(title: title, folder: entry.catalogName, details: details)
                    .layoutPriority(-1)
                Spacer()
                Toggle("Link zoom and pan", isOn: $linked)
                    .toggleStyle(.checkbox)
                if let isReviewed {
                    Button(action: toggleReviewed) {
                        if isReviewed {
                            Label("Undo Reviewed", systemImage: "checkmark.circle.fill")
                        } else {
                            Label("Mark Reviewed", systemImage: "checkmark.circle")
                        }
                    }
                    .disabled(isUpdatingReview)
                }
            }
            AIAssessmentDetails(entry: entry)
            if isReviewed == nil {
                Text("Review is available when the original burst matches a burst in the open catalog.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var title: String {
        if let burstPosition { return ReviewTitleBlock.burstTitle(position: burstPosition) }
        if let number = entry.burstNumber { return String(localized: "Burst \(number)") }
        return String(localized: "Burst assessment")
    }

    private var details: [String] {
        var details = [String(localized: "\(entry.result.assessedCount) of \(entry.frames.count) frames assessed")]
        if let confidence = entry.burstConfidence {
            details.append(String(localized: assessmentConfidence(confidence)))
        }
        return details
    }
}

private struct AIAssessmentDetails: View {
    let entry: AIAssessmentEntry

    var body: some View {
        DisclosureGroup("Assessment details") {
            VStack(alignment: .leading, spacing: 6) {
                if let catalog = entry.catalogName {
                    LabeledContent("Source catalog") { Text(verbatim: catalog) }
                }
                LabeledContent("Requested") {
                    Text(entry.requestedAt, format: .dateTime)
                }
                LabeledContent("Model") { Text(verbatim: entry.result.model) }
                LabeledContent("Criteria") {
                    Text(entry.request.rubric.map { String(localized: assessmentCriterion($0)) }.formatted(.list(type: .and)))
                }
                LabeledContent("Request ID") { Text(verbatim: entry.id.uuidString).textSelection(.enabled) }
            }
            .padding(.vertical, 8)
        }
    }
}

private struct AIAssessmentFrameHeader: View {
    let frame: AIAssessmentEntry.Frame?
    let role: LocalizedStringResource
    var softFrame: BurstSoftFrameEvidence?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let frame {
                Text(verbatim: frame.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack {
                    Text(role)
                    if let rank = frame.rank {
                        Text("Ranked #\(rank)")
                    }
                    if let softFrame {
                        Label {
                            Text(verbatim: softFrame.text)
                        } icon: {
                            Image(systemName: softFrame.isPossiblySoft ? "circle.dotted" : "checkmark.circle")
                        }
                        .fontWeight(softFrame.isPossiblySoft ? .semibold : nil)
                        .foregroundStyle(softFrame.isPossiblySoft ? .primary : .secondary)
                        .help(softFrame.help)
                        if let focus = softFrame.focus {
                            Text(verbatim: focus)
                                .help(BurstSoftFrameEvidence.focusHelp)
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AIAssessmentPane: View {
    let frame: AIAssessmentEntry.Frame?
    let rubric: [String]
    let access: RawCullCatalogGrant?
    let accessChecked: Bool
    let isTagged: Bool?
    let tagLockedByRating: Bool
    let hasDuplicateFilename: Bool
    let toggleTag: () -> Void
    @Binding var viewport: ComparisonViewportInteractionState
    let height: CGFloat
    let file: FileItem?
    let rating: RatingDisplay
    let subjectLabel: String?
    let entryRecommendation: String?
    let isActive: Bool
    let activate: () -> Void

    var body: some View {
        if let frame {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    if let summary = frame.summary(for: rubric) {
                        Text(verbatim: summary)
                            .font(.callout)
                            .lineLimit(2)
                            .help(summary)
                    }
                    Spacer(minLength: 0)
                    if let isTagged {
                        Button(action: toggleTag) {
                            Label(tagLockedByRating ? "Tagged" : isTagged ? "Untag" : "Tag",
                                  systemImage: isTagged ? "tag.fill" : "tag")
                        }
                        .disabled(hasDuplicateFilename || tagLockedByRating)
                        .help(tagLockedByRating ? "Tagged by its star rating. Change the rating to untag it." : "")
                        .accessibilityLabel(tagLockedByRating ? Text("\(frame.name) is tagged by its star rating")
                            : isTagged ? Text("Untag \(frame.name)") : Text("Tag \(frame.name)"))
                    }
                }
                .frame(minHeight: 36, alignment: .topLeading)

                if hasDuplicateFilename {
                    Text("Tagging is unavailable because more than one file in the open catalog has this filename.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                AIAssessmentPreview(
                    frame: frame, access: access, accessChecked: accessChecked, viewport: $viewport,
                    file: file, rating: rating, subjectLabel: subjectLabel, isSuggested: frame.id == entryRecommendation, activate: activate,
                )
                .id(frame.id)
                .frame(height: height)

                HStack {
                    if let image = frame.outcome?.assessedImage {
                        if image.kind == "preview" {
                            Text("Assessed preview · \(image.width) × \(image.height)")
                        } else {
                            Text("Assessed image · \(image.kind) · \(image.width) × \(image.height)")
                        }
                    }
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                AIAssessmentFindings(outcome: frame.outcome, rubric: rubric)
                    .id(frame.id)
            }
            .padding(12)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isActive ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isActive ? 2 : 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct AIAssessmentFindings: View {
    let outcome: MCPPhotoAssessmentResult.Photo?
    let rubric: [String]

    var body: some View {
        if let findings = outcome?.findings {
            DisclosureGroup("AI findings and scores") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(rubric, id: \.self) { field in
                        VStack(alignment: .leading, spacing: 3) {
                            LabeledContent {
                                if let score = findings[field]?.score {
                                    Text("\(score)/5").monospacedDigit()
                                } else {
                                    Text("Unknown")
                                }
                            } label: {
                                Text(assessmentCriterion(field)).font(.subheadline.bold())
                            }
                            if let evidence = findings[field]?.evidence, !evidence.isEmpty {
                                Text(verbatim: evidence)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        } else if let error = outcome?.errorCode {
            Label {
                Text(assessmentError(error))
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .foregroundStyle(.secondary)
        } else {
            Text("This frame wasn’t assessed.")
                .foregroundStyle(.secondary)
        }
    }

    private func assessmentError(_ code: String) -> LocalizedStringResource {
        switch code {
        case "unreadablePhoto": "Assessment failed because the model’s preview couldn’t be read."
        case "invalidAssessment": "Assessment failed because the model returned an invalid response."
        default: "Assessment failed for this frame."
        }
    }
}

private func assessmentCriterion(_ field: String) -> LocalizedStringResource {
    switch field {
    case "composition": "Composition"
    case "exposure": "Exposure"
    case "subjectVisibility": "Subject visibility"
    default: "Custom criterion"
    }
}

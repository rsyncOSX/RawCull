import CryptoKit
import Foundation

/// Kind is a phantom type that keeps IDs from different review domains distinct.
nonisolated struct ReviewID<Kind: Sendable>: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String
}

nonisolated enum ReviewImageKind: Sendable {}
nonisolated enum ReviewSubjectKind: Sendable {}
nonisolated enum ReviewRegionKind: Sendable {}
nonisolated enum ReviewObservationKind: Sendable {}
nonisolated enum ReviewMeasurementKind: Sendable {}
nonisolated enum ReviewLimitationKind: Sendable {}
nonisolated enum ReviewReportKind: Sendable {}
nonisolated enum ReviewWorkKind: Sendable {}

typealias ReviewImageID = ReviewID<ReviewImageKind>
typealias ReviewSubjectID = ReviewID<ReviewSubjectKind>
typealias ReviewRegionID = ReviewID<ReviewRegionKind>
typealias ReviewObservationID = ReviewID<ReviewObservationKind>
typealias ReviewMeasurementID = ReviewID<ReviewMeasurementKind>
typealias ReviewLimitationID = ReviewID<ReviewLimitationKind>
typealias ReviewReportID = ReviewID<ReviewReportKind>
typealias ReviewWorkID = ReviewID<ReviewWorkKind>

nonisolated enum ReviewDepth: String, Codable, CaseIterable, Sendable {
    case standard, deep, exhaustive
    var cropsPerImage: Int {
        switch self { case .standard: 3
        case .deep: 8
        case .exhaustive: 16 }
    }

    var selectionCrops: Int {
        switch self { case .standard: 16
        case .deep: 32
        case .exhaustive: 64 }
    }

    var followupsPerImage: Int {
        switch self { case .standard: 0
        case .deep: 2
        case .exhaustive: 4 }
    }

    var selectionFollowups: Int {
        switch self { case .standard: 0
        case .deep: 8
        case .exhaustive: 16 }
    }

    var pairCap: Int {
        switch self { case .standard: 0
        case .deep: 2
        case .exhaustive: 4 }
    }
}

/// What a review run asks. A preset picks the stages; `ReviewDepth` only sets
/// crop and follow-up limits for presets that inspect crops.
nonisolated enum ReviewPreset: String, Codable, CaseIterable, Sendable {
    /// Subject masks, focus measurement and CLIP relevance. Never uses Qwen.
    case focusCheck
    /// One Qwen pass on the whole photo.
    case describe
    /// Every stage. Saved runs without a preset are full runs.
    case full

    /// Focus check has no Qwen overview to name concepts, so it segments the
    /// generic subject, like Deep AI Review's full-subject prompt.
    static let focusConcepts = ["subject"]

    var title: LocalizedStringResource {
        switch self {
        case .focusCheck: "Focus check"
        case .describe: "Describe"
        case .full: "Full"
        }
    }

    var stages: Set<ReviewStage> {
        switch self {
        case .focusCheck: [.source, .segmentation, .identity, .measurement, .clip]
        case .describe: [.source, .overview]
        case .full: Set(ReviewStage.allCases)
        }
    }

    /// A run cannot start without these.
    var requiredModels: Set<String> {
        switch self {
        case .focusCheck: ["sam"]
        case .describe, .full: ["qwen"]
        }
    }

    /// Every model a stage of this preset can use. Missing optional models degrade the run.
    var usedModels: Set<String> {
        Set(stages.compactMap(\.modelKey))
    }

    func includes(_ stage: ReviewStage) -> Bool {
        stages.contains(stage)
    }
}

nonisolated struct ReviewFileSnapshot: Codable, Equatable, Sendable {
    let id: ReviewImageID
    let fileID: UUID
    let url: URL
    let displayName: String
    let fingerprint: String
    var normalizedAFPoint: CGPoint?
    var iso: Int?

    /// Always the file as it is now; URL caches resource values per instance.
    static func fingerprint(_ url: URL) throws -> String {
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey])
        guard values.fileSize != nil else { throw ReviewRunError.sourceUnavailable }
        return ReviewCompatibility.digest("\(url.standardizedFileURL.path)|\(values.fileSize ?? -1)|\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)|\(String(describing: values.fileResourceIdentifier))")
    }
}

nonisolated struct ReviewModelSnapshot: Codable, Equatable, Sendable {
    let identity: String
    let runtimeVersion: String
    let preprocessing: String
    let encoderWidth: Int
    let encoderHeight: Int
    let contextTokens: Int?
    let imageTokens: Int?
}

nonisolated enum ReviewInputRetentionPolicy: String, Codable, Sendable {
    case compact, exactInputs
}

nonisolated struct ReviewUserRegion: Codable, Equatable, Sendable {
    let imageID: ReviewImageID
    let normalizedRect: CGRect
    let purpose: String
}

/// A pipeline contract may intentionally retain unchanged stage schemas.
nonisolated enum ReviewPipelineContract {
    static let version = "combined-v22"
    static let renderVersion = "review-srgb-v1"
    static let stageVersions = Dictionary(uniqueKeysWithValues: ReviewStage.allCases.map {
        ($0, [.reconciliation, .report, .comparison].contains($0) ? "combined-v22" : $0 == .overview ? "combined-v10" : $0 == .cropObservation ? "combined-v21" : $0 == .measurement ? "combined-v7" : [.segmentation, .identity].contains($0) ? "combined-v6" : "combined-v1")
    })

    static func validate(_ snapshot: ReviewRunSnapshot) throws {
        guard snapshot.pipelineVersion == version, snapshot.renderVersion == renderVersion,
              snapshot.stageVersions == stageVersions else { throw ReviewRunError.incompatible }
    }
}

nonisolated struct ReviewRunSnapshot: Codable, Equatable, Sendable {
    var diagnosticRetention: ReviewDiagnosticRetention?
    let id: UUID
    let files: [ReviewFileSnapshot]
    let criteria: String
    let depth: ReviewDepth
    let sourcePreference: String
    let retentionPolicy: ReviewInputRetentionPolicy
    let renderVersion: String
    let models: [String: ReviewModelSnapshot]
    let stageVersions: [ReviewStage: String]
    let responseTokens: Int
    let pipelineVersion: String
    let created: Date
    let expandedSelectionPlan: String?
    var userRegions: [ReviewUserRegion]?
    /// Absent in runs saved before presets existed; those are full runs.
    var preset: ReviewPreset?

    var effectivePreset: ReviewPreset {
        preset ?? .full
    }

    func validate() throws {
        for region in userRegions ?? [] {
            guard files.contains(where: { $0.id == region.imageID }), region.normalizedRect.isFiniteReviewRect,
                  CGRect(x: 0, y: 0, width: 1, height: 1).contains(region.normalizedRect), !region.purpose.isEmpty else { throw ReviewRunError.invalidSnapshot }
        }
        guard !files.isEmpty, files.count <= 8 || !(expandedSelectionPlan?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
              Set(files.map(\.id)).count == files.count,
              Set(files.map(\.fileID)).count == files.count,
              !criteria.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ReviewSourcePreference(rawValue: sourcePreference) != nil,
              (1 ... 4096).contains(responseTokens),
              effectivePreset.requiredModels.isSubset(of: Set(models.keys)),
              Set(models.keys).isSubset(of: effectivePreset.usedModels) else { throw ReviewRunError.invalidSnapshot }
    }
}

nonisolated enum ReviewStage: String, Codable, CaseIterable, Sendable {
    case source, overview, segmentation, identity, measurement, clip, cropObservation, reconciliation, report, comparison
    var goalDependent: Bool {
        self == .clip || self == .cropObservation || self == .reconciliation || self == .report || self == .comparison
    }

    var modelKey: String? {
        switch self {
        case .overview, .cropObservation, .reconciliation, .report, .comparison: "qwen"
        case .segmentation: "sam"
        case .clip: "clip"
        default: nil
        }
    }
}

nonisolated struct ReviewCompatibility: Codable, Equatable, Sendable {
    let fields: [String: String]
    var key: String {
        Self.digest(fields.keys.sorted().map { "\($0)=\(fields[$0] ?? "")" }.joined(separator: "\n"))
    }

    static func make(snapshot: ReviewRunSnapshot, image: ReviewFileSnapshot, stage: ReviewStage,
                     sourceRender: String = "", region: String = "") throws -> Self {
        var fields = ["file": image.fingerprint, "render": snapshot.renderVersion,
                      "sourcePreference": snapshot.sourcePreference, "sourceRender": sourceRender,
                      "pipeline": snapshot.pipelineVersion, "stage": stage.rawValue,
                      "stageVersion": snapshot.stageVersions[stage] ?? "unversioned", "region": region]
        // Full runs keep the keys they had before presets, so saved artifacts stay valid.
        if snapshot.effectivePreset != .full {
            fields["preset"] = snapshot.effectivePreset.rawValue
        }
        if snapshot.pipelineVersion == ReviewPipelineContract.version, [.segmentation, .identity, .measurement, .reconciliation, .report, .comparison].contains(stage) {
            fields["subjectPriority"] = ReviewSubjectPriority.version
            fields["registration"] = ReviewMaskRegistration.version
            fields["maskContract"] = SubjectMaskContract.version
            fields["scorerSemantics"] = SubjectMaskFocusScorer.semanticsVersion
            if let iso = image.iso {
                fields["iso"] = "\(iso)"
            }
        }
        if let point = image.normalizedAFPoint {
            fields["autofocusPoint"] = "\(point.x),\(point.y)"
        }
        if stage == .comparison {
            fields["selection"] = snapshot.files.sorted { $0.id.rawValue < $1.id.rawValue }.map { $0.id.rawValue + ":" + $0.fingerprint }.joined(separator: "|")
        }
        if stage.goalDependent {
            fields["criteria"] = snapshot.criteria
        }
        if let key = stage.modelKey {
            guard let model = snapshot.models[key] else { throw ReviewRunError.modelUnavailable }
            fields["model"] = model.identity
            fields["runtime"] = model.runtimeVersion
            fields["preprocessing"] = model.preprocessing
            fields["encoder"] = "\(model.encoderWidth)x\(model.encoderHeight)"
            if key == "qwen" {
                fields["responseTokens"] = String(snapshot.responseTokens)
            }
        }
        if stage == .identity || stage.goalDependent {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            fields["userRegions"] = try Self.digest(String(decoding: encoder.encode(snapshot.userRegions), as: UTF8.self))
            fields["depth"] = snapshot.depth.rawValue
        }
        return Self(fields: fields)
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

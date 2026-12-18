//
//  ScoringParametersSheetView.swift
//  RawCull
//

import SwiftUI

struct ScoringParametersSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var config: FocusDetectorConfig
    @Binding var thumbnailMaxPixelSize: Int
    @Binding var scoringQuality: SharpnessScoringQuality
    @Binding var scoringSource: SharpnessScoringSource
    @Binding var usesOutline: Bool
    /// SAM 3 is missing, so turning outline scoring on would have no effect yet.
    let outlineIsUnavailable: Bool
    /// Photos in the open catalog, or 0.
    let photoCount: Int
    let outlineSecondsPerPhoto: Double
    /// The catalog is already scored with these settings, so changing them would cost time.
    let hasCurrentScores: Bool

    /// What the faster settings replaced, for Undo.
    @State private var replacedSettings: StandardScoringSettings?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Scoring Parameters", systemImage: "slider.horizontal.3")
                    .font(.title3.bold())
                HelpButton(topic: .sharpness)
                Spacer()
                Button("Reset") {
                    let defaults = FocusDetectorConfig()
                    config = defaults
                    thumbnailMaxPixelSize = SharpnessScoringSizeOption.minimumPixelSize
                    scoringQuality = .fast
                    scoringSource = .embeddedPreview
                    usesOutline = false
                    replacedSettings = nil
                    saveScoringSettings()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                Button("Done") {
                    saveScoringSettings()
                    dismiss()
                }
                .keyboardShortcut(.return)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 16) {
                        outlineSection
                        scoringResolutionSection
                    }
                    .frame(maxWidth: .infinity, alignment: .top)

                    VStack(spacing: 16) {
                        subjectDetectionSection
                        Group {
                            subjectWeightingSection
                            borderSection
                        }
                        .disabled(outlineGivesScore)
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .padding(20)
            }
        }
        .frame(minWidth: 680, idealWidth: 720, maxWidth: 780, maxHeight: 620)
        .onAppear {
            thumbnailMaxPixelSize = SharpnessScoringSizeOption.normalizedPixelSize(
                thumbnailMaxPixelSize,
            )
        }
    }

    /// The outline score ignores subject weighting and the border inset.
    private var outlineGivesScore: Bool {
        usesOutline && !outlineIsUnavailable
    }

    private var outlineSection: some View {
        GroupBox("Subject Outline") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Measure only inside the bird or animal", isOn: $usesOutline)
                Text("Finds the subject's outline with SAM 3 and measures it in the full-size preview. Ranks soft frames in a burst more reliably, especially for small birds and sharp backgrounds, but takes 2–3 seconds per photo. Nothing is rejected automatically. The other settings here then don't change the score. Re-score to apply.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if outlineIsUnavailable {
                    Label("Needs the SAM 3 model. Install it in Settings → AI. Until then, RawCull uses the standard score.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if photoCount > 0 {
                    Text("\(photoCount) photos in this catalog: \(ScoringTime.text(seconds: Double(photoCount) * outlineSecondsPerPhoto)).")
                        .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var scoringResolutionSection: some View {
        GroupBox("Scoring Resolution") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Quality", selection: qualityChoice) {
                    ForEach(SharpnessScoringQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                .pickerStyle(.segmented)

                Text("Fast is the default. Balanced and High Precision blend in a fine-detail pass for better small-subject ranking at higher compute cost. High Precision also switches to 2048 px.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Picker("Thumbnail size", selection: $thumbnailMaxPixelSize) {
                    ForEach(SharpnessScoringSizeOption.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)

                Text("Larger thumbnails give more accurate sharpness scores, especially at high ISO, but scoring takes proportionally longer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Picker("Source", selection: $scoringSource) {
                    ForEach(SharpnessScoringSource.allCases) { source in
                        Text(source.title).tag(source)
                    }
                }
                .pickerStyle(.segmented)

                Text(scoringSource.help)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                fasterSettingsHint
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// Choosing High Precision also chooses its size. Undo sets both itself.
    private var qualityChoice: Binding<SharpnessScoringQuality> {
        Binding(
            get: { scoringQuality },
            set: { quality in
                scoringQuality = quality
                if quality == .highPrecision {
                    thumbnailMaxPixelSize = SharpnessScoringSizeOption.highPrecisionDefaultPixelSize
                }
            },
        )
    }

    private var standardSettings: StandardScoringSettings {
        get {
            StandardScoringSettings(quality: scoringQuality, pixelSize: thumbnailMaxPixelSize, source: scoringSource)
        }
        nonmutating set {
            scoringQuality = newValue.quality
            thumbnailMaxPixelSize = newValue.pixelSize
            scoringSource = newValue.source
        }
    }

    /// With Subject Outline on, the settings above only cost time, so offer the fastest ones.
    @ViewBuilder
    private var fasterSettingsHint: some View {
        if outlineGivesScore {
            if standardSettings == .fastest {
                if let replacedSettings {
                    hint("These are the fastest settings for the outline score.", icon: "checkmark", action: "Undo") {
                        standardSettings = replacedSettings
                        self.replacedSettings = nil
                    }
                }
            } else if !hasCurrentScores {
                hint(
                    "These settings add time but don’t change the outline score.",
                    icon: "info.circle",
                    action: "Use the Fastest Settings",
                ) {
                    replacedSettings = standardSettings
                    standardSettings = .fastest
                }
            }
        }
    }

    private func hint(
        _ text: LocalizedStringKey, icon: String, action: LocalizedStringKey, perform: @escaping () -> Void,
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action, action: perform)
                        .buttonStyle(.link)
                }
            }
            .font(.caption)
        }
    }

    private var borderSection: some View {
        GroupBox("Border") {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Border inset")
                        .font(.caption)
                    Spacer()
                    Text("\(Int((config.borderInsetFraction * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $config.borderInsetFraction, in: 0.0 ... 0.10, step: 0.01)
                    .controlSize(.small)
                Text("Leaves out this much of the picture along each edge, so artifacts at the border don't inflate the score")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var subjectDetectionSection: some View {
        GroupBox("Subject Detection") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Classify subject during scoring", isOn: $config.enableSubjectClassification)
                Text("Runs an additional Vision classification pass to label each thumbnail with the detected subject, such as animal or bird. Adds 10-20% to scoring time. Disable for faster re-scores when the badge label is not needed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var subjectWeightingSection: some View {
        GroupBox("Subject Weighting") {
            VStack(spacing: 12) {
                LabeledSlider(
                    label: "Subject weight",
                    value: $config.salientWeight,
                    range: 0.0 ... 1.0,
                    hint: "0 = full-frame score only · 1 = subject region only. Higher values make the score reflect how sharp the subject is rather than the background",
                )

                LabeledSlider(
                    label: "Subject size bonus",
                    value: $config.subjectSizeFactor,
                    range: 0.0 ... 3.0,
                    hint: "Gives a proportional score bonus for larger subjects in frame (closer subjects fill more of the frame). 0 = disabled",
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func saveScoringSettings() {
        SettingsViewModel.shared.scoringBorderInsetFraction = config.borderInsetFraction
        SettingsViewModel.shared.scoringEnableSubjectClassification = config.enableSubjectClassification
        SettingsViewModel.shared.scoringSalientWeight = config.salientWeight
        SettingsViewModel.shared.scoringSubjectSizeFactor = config.subjectSizeFactor
        SettingsViewModel.shared.scoringThumbnailMaxPixelSize = SharpnessScoringSizeOption.normalizedPixelSize(
            thumbnailMaxPixelSize,
        )
        SettingsViewModel.shared.scoringQuality = scoringQuality
        SettingsViewModel.shared.scoringSource = scoringSource
        SettingsViewModel.shared.scoringUsesOutline = usesOutline
        Task { await SettingsViewModel.shared.saveSettings() }
    }
}

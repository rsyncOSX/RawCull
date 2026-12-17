import SwiftUI

/// Quiet panel below the opening text: how focus scoring is set up, and which AI
/// models are installed. Appears once the stored settings are applied.
struct OpeningSummaryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SharpnessScoringModel.self) private var sharpness
    @Environment(WorkspacePresentationModel.self) private var presentation
    let aiSettingsModel: RawCullAISettingsModel

    private var isReady: Bool {
        sharpness.hasAppliedStoredSettings
    }

    var body: some View {
        // Leave it out rather than push the opening text aside in a small window.
        ViewThatFits {
            panel(HStackLayout(alignment: .top, spacing: 36))
            panel(VStackLayout(alignment: .leading, spacing: 18))
            Color.clear.frame(width: 0, height: 0)
        }
        .font(.system(size: 11))
        .opacity(isReady ? 1 : 0)
        .disabled(!isReady)
        .accessibilityHidden(!isReady)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.5), value: isReady)
    }

    private func panel(_ layout: some Layout) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(spacing: 14) {
            layout {
                scoringSection
                modelSection
            }
            Text("The AI models run on this Mac.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .background(.primary.opacity(0.04), in: shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 1) }
    }

    private var scoringSection: some View {
        section("Focus Scoring", rows: OpeningSummary.scoring(
            usesOutline: sharpness.usesOutline,
            sam3: aiSettingsModel.capabilities.segmentationModelStatus(for: .sam3),
            source: sharpness.scoringSource,
            quality: sharpness.scoringQuality,
            pixelSize: sharpness.effectiveThumbnailMaxPixelSize,
        )) {
            Button("Change…") {
                presentation.activeSheet = .scoringParams
            }
            .accessibilityLabel("Change Scoring Parameters")
        }
    }

    private var modelSection: some View {
        section("AI Models", rows: OpeningSummary.models(
            capabilities: aiSettingsModel.capabilities, qwen: aiSettingsModel.qwenModelStatus,
        )) {
            SettingsLink { Text("Settings…") }
        }
    }

    /// Both sections share one width and row height, so their rules and rows line up.
    private func section(
        _ title: LocalizedStringKey,
        rows: [OpeningSummaryRow],
        @ViewBuilder action: () -> some View,
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .fontWeight(.semibold)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                action()
                    .buttonStyle(.link)
            }
            Divider()
            ForEach(rows) { row in
                OpeningSummaryRowView(row: row)
            }
        }
        .lineLimit(1)
        .frame(width: 280)
    }
}

private struct OpeningSummaryRowView: View {
    /// Deep green that still reads clearly on the dark opening background.
    private static let installedGreen = Color(red: 0.18, green: 0.65, blue: 0.37)

    let row: OpeningSummaryRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(row.title)
                Spacer(minLength: 12)
                if let icon {
                    Image(systemName: icon)
                        .accessibilityHidden(true)
                        .foregroundStyle(statusStyle)
                }
                Text(row.status)
                    .foregroundStyle(statusStyle)
            }
            Text(row.detail)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: String? {
        switch row.state {
        case .installed: "checkmark.circle.fill"
        case .problem: "exclamationmark.triangle"
        case .plain, .notInstalled, .checking: nil
        }
    }

    private var statusStyle: AnyShapeStyle {
        switch row.state {
        case .installed: AnyShapeStyle(Self.installedGreen)
        case .problem: AnyShapeStyle(.orange)
        case .plain, .notInstalled, .checking: AnyShapeStyle(.secondary)
        }
    }
}

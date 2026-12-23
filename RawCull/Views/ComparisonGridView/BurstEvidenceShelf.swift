import OSLog
import RawCullCore
import SwiftUI

struct BurstEvidenceShelf: View {
    let file: FileItem
    let image: NSImage?
    let rating: RatingDisplay
    let rank: Int
    let frameCount: Int
    let sharpness: Float?
    let overallScore: Float?
    let assessmentSummary: String?
    let compareWithSharpest: (() -> Void)?
    let exif: ExifSummary
    var softFrame: BurstSoftFrameEvidence?

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 16) {
                HStack(spacing: 9) {
                    Text(file.name)
                        .font(.callout.weight(.semibold).monospaced())
                        .lineLimit(1)

                    evidenceBadge("#\(rank) / \(frameCount)", color: .secondary)
                        .help("Position in the current burst order.")
                }

                Divider().frame(height: 34)

                VStack(alignment: .trailing, spacing: 3) {
                    scoreRow("Normalized sharpness", value: sharpness)
                        .help("Measured sharpness scaled to the maximum used by the ranking.")
                    scoreRow("Ranking score", value: overallScore)
                        .help("Weighted score using sharpness, focus-point availability, subject saliency, and capture metadata.")
                }
                .frame(minWidth: 108)

                HistogramView(nsImage: image, height: 42)
                    .frame(width: 110)
                    .accessibilityLabel("Luminance histogram")

                VStack(alignment: .trailing, spacing: 3) {
                    Text(exif.exposureParts.joined(separator: "   "))
                    Text(exif.gearParts.joined(separator: "   "))
                        .foregroundStyle(.secondary)
                }
                .font(.caption.monospaced())
                .lineLimit(1)
                .frame(maxWidth: 560, alignment: .trailing)
            }
            if assessmentSummary != nil || compareWithSharpest != nil || softFrame != nil {
                HStack {
                    if let softFrame {
                        Label {
                            Text(verbatim: softFrame.text)
                        } icon: {
                            Image(systemName: softFrame.isPossiblySoft ? "circle.dotted" : "checkmark.circle")
                        }
                        .font(softFrame.isPossiblySoft ? .caption.weight(.semibold) : .caption)
                        .foregroundStyle(softFrame.isPossiblySoft ? .primary : .secondary)
                        .fixedSize()
                        .help(softFrame.help)
                        if let focus = softFrame.focus {
                            Label {
                                Text(verbatim: focus)
                            } icon: {
                                Image(systemName: softFrame.isFocusOffSubject ? "scope" : "viewfinder")
                            }
                            .font(softFrame.isFocusOffSubject ? .caption.weight(.semibold) : .caption)
                            .foregroundStyle(softFrame.isFocusOffSubject ? .primary : .secondary)
                            .fixedSize()
                            .help(BurstSoftFrameEvidence.focusHelp)
                        }
                        if assessmentSummary != nil {
                            Divider().frame(height: 12)
                        }
                    }
                    if let assessmentSummary {
                        Label("AI note", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .fixedSize()
                        Text(verbatim: assessmentSummary)
                            .font(.caption)
                            .lineLimit(1)
                            .help(assessmentSummary)
                    }
                    Spacer(minLength: 0)
                    if let compareWithSharpest {
                        Button("Compare with sharpest", action: compareWithSharpest)
                            .controlSize(.small)
                            .help("Compare the saved recommendation with the frame that has the highest measured sharpness.")
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: .rect(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(.white.opacity(0.15), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
    }

    private func scoreRow(_ title: LocalizedStringKey, value: Float?) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            Text(value.map(percent) ?? "—")
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .font(.caption)
    }

    private func percent(_ value: Float) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func evidenceBadge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold).monospaced())
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(color.opacity(0.13), in: .rect(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(color.opacity(0.45), lineWidth: 1)
            }
    }
}

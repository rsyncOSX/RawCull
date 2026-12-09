import SwiftUI

/// The burst title shared by Burst review and AI Assessment: a bold title
/// over one line with the catalog folder and short facts about the burst.
struct ReviewTitleBlock: View {
    let title: String
    let folder: String?
    let details: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.title3.bold())
                .lineLimit(1)
            HStack(spacing: 6) {
                if let folder {
                    Label { Text(verbatim: folder) } icon: { Image(systemName: "folder") }
                }
                ForEach(Array(details.enumerated()), id: \.offset) { index, detail in
                    if index > 0 || folder != nil {
                        Text(verbatim: "·").accessibilityHidden(true)
                    }
                    Text(verbatim: detail)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
    }

    /// "Burst 02": the burst's position in the burst list, as both views show it.
    static func burstTitle(position: Int) -> String {
        String(localized: "Burst \(position.formatted(.number.precision(.integerLength(2))))")
    }
}

import SwiftUI

struct BurstShortcutGuide: View {
    var showsSoftFrameKeys = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                shortcut("R", action: "burst list")
                separator
                shortcut("P/N", action: "frame")
                separator
                shortcut("+/−", action: "zoom")
                separator
                shortcut("2–5", action: "rate")
                separator
                shortcut("0", action: "pick")
                separator
                shortcut("X", action: "reject")
                separator
                shortcut("B", action: "keep top")
                separator
                shortcut("L", action: "later")
                if showsSoftFrameKeys {
                    separator
                    shortcut("C", action: "check soft")
                    separator
                    shortcut("V", action: "next soft")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.white.opacity(0.12), lineWidth: 1)
            }
        }
        .scrollIndicators(.hidden)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsSoftFrameKeys
            ? "Keyboard shortcuts: R returns to the burst list, P or N changes frame, plus or minus zooms, 2 through 5 rates, 0 picks, X rejects, B keeps the top frame, L saves the burst for later, C checks for soft frames, and V goes to the next possibly soft frame"
            : "Keyboard shortcuts: R returns to the burst list, P or N changes frame, plus or minus zooms, 2 through 5 rates, 0 picks, X rejects, B keeps the top frame, and L saves the burst for later")
    }

    private func shortcut(_ key: String, action: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
            Text(action)
        }
    }

    private var separator: some View {
        Text("·")
            .accessibilityHidden(true)
    }
}

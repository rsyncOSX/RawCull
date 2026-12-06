//
//  SharpnessSortSectionHeader.swift
//  RawCull
//
//  Marks where a burst (or a rank tier) starts while the grid or the loupe
//  strip is sorted by sharpness.
//

import SwiftUI

struct SharpnessSortSectionHeader: View {
    let title: String
    let count: Int
    /// The narrow loupe strip drops the trailing rule and stacks tighter.
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.stack.3d.up")
                .foregroundStyle(.secondary)
            Text(title)
                .fontWeight(.semibold)
                .lineLimit(1)
            Text("\(count)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if !compact {
                Rectangle()
                    .fill(.secondary.opacity(0.35))
                    .frame(height: 1)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, compact ? 6 : 10)
        .padding(.bottom, compact ? 0 : 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

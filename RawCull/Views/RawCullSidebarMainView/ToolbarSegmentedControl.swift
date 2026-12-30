//
//  ToolbarSegmentedControl.swift
//  RawCull
//

import AppKit
import SwiftUI

/// One choice in a `ToolbarSegmentedControl`.
struct ToolbarSegment<ID: Hashable> {
    let id: ID
    let title: LocalizedStringResource
    var systemImage: String?
    let help: LocalizedStringResource
    let isEnabled: Bool
}

/// A segmented control whose segments can be disabled one by one, and which also reports
/// a click on the selected segment. A segmented `Picker` ignores that click, but here it
/// is how a comparison is left.
struct ToolbarSegmentedControl<ID: Hashable>: NSViewRepresentable {
    let label: LocalizedStringResource
    let segments: [ToolbarSegment<ID>]
    /// Nothing is highlighted when the selection is nil.
    let selection: ID?
    let onSelect: (ID) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.trackingMode = .selectOne
        control.target = context.coordinator
        control.action = #selector(Coordinator.segmentClicked(_:))
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        control.setAccessibilityLabel(String(localized: label))
        if control.segmentCount != segments.count {
            control.segmentCount = segments.count
        }
        for (index, segment) in segments.enumerated() {
            let title = String(localized: segment.title)
            if let systemImage = segment.systemImage {
                control.setImage(NSImage(systemSymbolName: systemImage, accessibilityDescription: title), forSegment: index)
            } else {
                control.setLabel(title, forSegment: index)
            }
            control.setToolTip(String(localized: segment.help), forSegment: index)
            control.setEnabled(segment.isEnabled, forSegment: index)
        }
        control.selectedSegment = selectedIndex
    }

    func sizeThatFits(_: ProposedViewSize, nsView: NSSegmentedControl, context _: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    private var selectedIndex: Int {
        segments.firstIndex { $0.id == selection } ?? -1
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ToolbarSegmentedControl

        init(_ parent: ToolbarSegmentedControl) {
            self.parent = parent
        }

        @objc func segmentClicked(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard parent.segments.indices.contains(index) else { return }
            // The model decides what is selected; a refused choice must not stay highlighted.
            sender.selectedSegment = parent.selectedIndex
            parent.onSelect(parent.segments[index].id)
        }
    }
}

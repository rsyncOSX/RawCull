//
//  XMPExchangeSheet.swift
//  RawCull
//

import SwiftUI
import XMPSidecarKit
import XMPSidecarUI

/// The latest progress report, kept on the main actor for the sheet.
@MainActor @Observable
final class XMPExchangeProgressModel {
    private(set) var current: XMPExchangeProgress?

    /// A handler for the engine: hops to the main actor and keeps the
    /// furthest report, as hops may arrive out of order.
    nonisolated func handler() -> XMPProgressHandler {
        { progress in
            Task { @MainActor in self.update(progress) }
        }
    }

    func reset() {
        current = nil
    }

    private func update(_ progress: XMPExchangeProgress) {
        if let current, current.phase == progress.phase, current.completed >= progress.completed {
            return
        }
        current = progress
    }
}

/// Export and import preview, conflict choice and result, built on
/// `XMPSidecarUI.XMPExchangePlanList`.
struct XMPExchangeSheet: View {
    @Environment(XMPExchangeController.self) private var xmp
    @Environment(\.dismiss) private var dismiss
    let direction: XMPExchangeDirection

    @State private var folder: URL?
    @State private var plan: XMPExchangePlan?
    @State private var resolutions: [String: ConflictResolution] = [:]
    @State private var showUnchanged = false
    @State private var results: [XMPApplyResult]?
    @State private var working = false
    @State private var failure: String?
    @State private var progress = XMPExchangeProgressModel()
    @State private var applyTask: Task<Void, Never>?

    private var title: String {
        direction == .export ? "Export Ratings to XMP Sidecars" : "Import Ratings from XMP Sidecars"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3).bold()
            if let folder {
                Text(folder.path(percentEncoded: false)).font(.caption).foregroundStyle(.secondary)
            }
            if let results {
                resultList(results)
                failureText
            } else if let plan {
                Toggle("Show unchanged (\(plan.entries.count { $0.action == .unchanged }))", isOn: $showUnchanged)
                XMPExchangePlanList(plan: shown(plan), resolutions: $resolutions)
                Text(summary(plan)).font(.callout)
                failureText
            } else if failure != nil {
                failureText
            } else {
                progressView(label: "Reading sidecars…")
            }
            if working {
                progressView(label: direction == .export ? "Writing sidecars…" : "Reading ratings…")
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                if working {
                    // Stops between files; the files already done are kept.
                    Button("Stop") { applyTask?.cancel() }
                        .keyboardShortcut(.cancelAction)
                } else if results == nil {
                    // Dismissing cancels the planning task too.
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                if results == nil {
                    Button(applyTitle) { startApply() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(plan == nil || working || applyCount == 0)
                } else {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding()
        .frame(minWidth: 900, minHeight: 520)
        .interactiveDismissDisabled(working)
        .task { await makePlan() }
    }

    @ViewBuilder
    private var failureText: some View {
        if let failure {
            Text(failure).foregroundStyle(.red)
        }
    }

    // MARK: - Plan

    private func makePlan() async {
        guard let catalogFolder = xmp.catalogFolder else {
            failure = XMPExchangeFailure.noCatalog.localizedDescription
            return
        }
        folder = catalogFolder
        progress.reset()
        do {
            plan = try await xmp.plan(direction, folder: catalogFolder, progress: progress.handler())
        } catch is CancellationError {
            // The sheet was closed while planning; nothing was written.
        } catch {
            failure = error.localizedDescription
        }
    }

    private func shown(_ plan: XMPExchangePlan) -> XMPExchangePlan {
        guard !showUnchanged else { return plan }
        return XMPExchangePlan(
            folder: plan.folder,
            direction: plan.direction,
            naming: plan.naming,
            entries: plan.entries.filter { $0.action != .unchanged },
        )
    }

    private var applyCount: Int {
        guard let plan else { return 0 }
        return plan.entries.count { entry in
            switch entry.action {
            case .createSidecar, .updateSidecar, .clearSidecarRating, .importRating: true
            case .conflict: (resolutions[entry.fileName] ?? .skip) != .skip
            default: false
            }
        }
    }

    private var applyTitle: String {
        direction == .export ? "Export \(applyCount) Files" : "Import \(applyCount) Ratings"
    }

    private func summary(_ plan: XMPExchangePlan) -> String {
        var counts: [String: Int] = [:]
        for entry in plan.entries {
            let key = switch entry.action {
            case .createSidecar: "create"
            case .updateSidecar: "update"
            case .clearSidecarRating: "clear"
            case .importRating: "import"
            case .unchanged: "unchanged"
            case .conflict: "conflict"
            case .skipped: "skipped"
            case .failed: "failed"
            }
            counts[key, default: 0] += 1
        }
        let order = ["create", "update", "clear", "import", "conflict", "skipped", "failed", "unchanged"]
        return order.compactMap { key in counts[key].map { "\($0) \(key)" } }.joined(separator: " · ")
    }

    // MARK: - Progress

    private func progressView(label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let current = progress.current {
                ProgressView(value: current.fractionCompleted) {
                    Text(label)
                } currentValueLabel: {
                    Text("\(current.completed) of \(current.total) · \(current.fileName)")
                }
            } else {
                ProgressView(label)
            }
        }
    }

    // MARK: - Apply

    private func startApply() {
        applyTask = Task { await apply() }
    }

    private func apply() async {
        guard let plan, let folder else { return }
        working = true
        failure = nil
        progress.reset()
        defer {
            working = false
            applyTask = nil
        }
        let outcome: XMPApplyOutcome
        do {
            outcome = try await xmp.apply(plan, resolutions: resolutions, progress: progress.handler())
        } catch {
            failure = error.localizedDescription
            return
        }
        let applied = outcome.results
        var messages: [String] = []
        if outcome.wasCancelled {
            let done = applied.count { $0.outcome != .cancelled }
            messages.append("Stopped after \(done) of \(applied.count) files. Plan again to carry on.")
        }
        if let stateError = outcome.stateError {
            // Sidecars were written but the exchange state was not saved. The
            // results still hold values to import; the next plan finds the
            // written files in step.
            messages.append(stateError.localizedDescription)
        }
        results = applied
        do {
            // Imported values (and "keep sidecar" choices on export) are stored
            // in the culling store and saved first, then recorded.
            try await xmp.storeImported(applied, plan: plan, catalog: folder)
        } catch {
            messages.append(error.localizedDescription)
        }
        failure = messages.isEmpty ? nil : messages.joined(separator: " ")
        xmp.checkSidecars(in: folder)
    }

    private func resultList(_ results: [XMPApplyResult]) -> some View {
        List(results.filter { ![.unchanged, .skipped, .cancelled].contains($0.outcome) }) { result in
            HStack {
                Text(result.fileName)
                Spacer()
                switch result.outcome {
                case .written:
                    Text("Sidecar written").foregroundStyle(.green)

                case let .importValue(rating):
                    let label = XMPExchangeAdapter.label(forRawCull: XMPExchangeAdapter.rawCullRating(fromXMP: rating))
                    Text("Imported: \(label)").foregroundStyle(.blue)

                case let .failed(error):
                    Text(error.localizedDescription).foregroundStyle(.red)

                default:
                    EmptyView()
                }
            }
        }
        .overlay {
            if results.allSatisfy({ [.unchanged, .skipped, .cancelled].contains($0.outcome) }) {
                Text("Nothing changed.").foregroundStyle(.secondary)
            }
        }
    }
}

/// Shown above the catalog when its sidecars hold new ratings.
struct XMPImportBannerView: View {
    @Environment(XMPExchangeController.self) private var xmp
    let banner: XMPImportBanner
    let reviewImport: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.message).fontWeight(.semibold)
                Text(banner.detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Review Import…", action: reviewImport)
                .buttonStyle(.borderedProminent)
            Button("Not Now") { xmp.dismissBanner() }
        }
        .padding(10)
        .background {
            Rectangle().fill(.bar)
                .overlay(Color.blue.opacity(0.08))
        }
    }
}

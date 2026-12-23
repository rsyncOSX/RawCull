//
//  CopyFilesView.swift
//  RsyncUI
//
//  Created by Thomas Evensen on 11/12/2023.
//

import OSLog
import SwiftUI

struct CopyFilesView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(CatalogController.self) private var catalogController
    @Environment(XMPExchangeController.self) private var xmp
    @Environment(WorkspacePresentationModel.self) private var presentation
    @Environment(RatingsModel.self) private var ratings
    @Environment(BurstWorkflowController.self) private var burstWorkflow

    @Binding var remoteDataNumbers: RemoteDataNumbers?
    @Binding var sheetType: SheetType?
    @Binding var showcopytask: Bool

    @State private var destinationCatalog: String = ""
    @State private var bookmarkStore = CopyBookmarkStore()

    @State private var executionManager: ExecuteCopyFiles?
    @State private var dryrun: Bool = true
    @State private var copyKeepers: Bool = true
    @State private var copyratedfiles: Int = 1
    @AppStorage("copyXMPSidecars") private var copySidecars: Bool = true
    @AppStorage("writeXMPSidecarsBeforeCopy") private var writeSidecarsFirst: Bool = true
    @State private var writingSidecars = false
    @State private var sidecarsNeedingExport: [String]?
    @State private var sidecarWriteFailures: [XMPSidecarWriteFailure]?

    @State private var copyFilesinProgress: Bool = false
    @State private var showResult: Bool = false
    @State private var completedResult: CopyDataResult?
    @State private var startupErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CopyOptionsSection(
                copyKeepers: $copyKeepers,
                copyratedfiles: $copyratedfiles,
                dryrun: $dryrun,
                copySidecars: $copySidecars,
                writeSidecarsFirst: $writeSidecarsFirst,
            )
            .disabled(copyFilesinProgress || writingSidecars)

            Divider()

            SourceAndDestinationSection(
                sourceCatalog: catalog.selectedSource?.url.path ?? "",
                destinationCatalog: $destinationCatalog,
                bookmarkStore: bookmarkStore,
            )
            .disabled(copyFilesinProgress || writingSidecars)

            if writingSidecars {
                ProgressView("Writing ratings to XMP sidecars…")
                    .padding(.vertical, 4)
            }

            if let sidecarsNeedingExport {
                needsExportView(sidecarsNeedingExport)
            }

            if let sidecarWriteFailures {
                writeFailedView(sidecarWriteFailures)
            }

            if copyFilesinProgress {
                ProgressView("Copying files…")
                    .padding(.vertical, 4)
            }

            if showResult, let numbers = remoteDataNumbers, let result = completedResult {
                copyResultView(numbers, result: result)
            }

            Spacer()
        }
        .padding()
        .frame(width: 560, height: 540)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    closeExecutionManager()
                    dismiss()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Copy") {
                    guard catalog.selectedSource != nil,
                          !destinationCatalog.isEmpty else { return }
                    showResult = false
                    startCopy()
                }
                .disabled(copyFilesinProgress || writingSidecars || catalog.selectedSource == nil || destinationCatalog.isEmpty)
            }
        }
        .onDisappear {
            closeExecutionManager()
        }
        .alert("Copy Not Started", isPresented: startupErrorIsPresented) {
            Button("OK", role: .cancel) {
                startupErrorMessage = nil
            }
        } message: {
            Text(startupErrorMessage ?? "")
        }
    }

    private func copyResultView(_ numbers: RemoteDataNumbers, result: CopyDataResult) -> some View {
        let succeeded = result.outcome == .success
        let color: Color = succeeded ? .green : .orange
        return HStack(spacing: 12) {
            Image(systemName: succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(color)
                .font(.title2)

            VStack(alignment: .leading, spacing: 2) {
                Text(result.operation.title(for: result.outcome))
                    .fontWeight(.medium)
                if case let .failed(message) = result.outcome {
                    Text(message)
                        .font(.caption)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .help(message)
                    Text(result.operation.dryRun ? "Review the output and retry." : "Some files may have been copied. Review the output before retrying.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if result.outcome == .cancelled {
                    Text(result.operation.dryRun ? "The dry run was cancelled." : "Some files may have been copied before cancellation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if numbers.datatosynchronize {
                    Text("\(numbers.filestransferredInt) files · \(numbers.totaltransferredfilessize)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Nothing to copy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("View rsync output") {
                sheetType = .detailsview
                showcopytask = true
            }
            .font(.caption)
        }
        .padding()
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func needsExportView(_ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                "Copy stopped: \(names.count) sidecars need a decision first (\(names.prefix(5).joined(separator: ", "))\(names.count > 5 ? ", …" : "")).",
                systemImage: "exclamationmark.triangle.fill",
            )
            .foregroundStyle(.orange)
            .font(.callout)
            Button("Open Export Ratings to XMP…") {
                presentation.openXMPExportAfterCopySheet = true
                closeExecutionManager()
                dismiss()
            }
        }
        .padding()
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func writeFailedView(_ failures: [XMPSidecarWriteFailure]) -> some View {
        let names = failures.prefix(5).map(\.fileName).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 6) {
            Label(
                "Nothing was copied: ratings could not be written to XMP sidecars for \(failures.count) photos (\(names)\(failures.count > 5 ? ", …" : "")).",
                systemImage: "exclamationmark.triangle.fill",
            )
            .foregroundStyle(.orange)
            .font(.callout)
            if let message = failures.first?.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .help(message)
            }
            Button("Copy Anyway") {
                sidecarWriteFailures = nil
                executeCopyFiles()
            }
            .disabled(copyFilesinProgress || writingSidecars || destinationCatalog.isEmpty)
            .help("Copies the photos. Sidecars that could not be written are copied as they are.")
        }
        .padding()
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    /// Writes changed ratings to sidecars first when asked to (never in a dry
    /// run), then starts rsync.
    private func startCopy() {
        startupErrorMessage = nil
        sidecarsNeedingExport = nil
        sidecarWriteFailures = nil
        guard writeSidecarsFirst, !dryrun, let folder = catalog.selectedSource?.url else {
            executeCopyFiles()
            return
        }
        let fileNames = fileNamesToCopy
        guard !fileNames.isEmpty else {
            executeCopyFiles()
            return
        }
        writingSidecars = true
        Task {
            defer { writingSidecars = false }
            do {
                switch try await xmp.writeSidecarsBeforeCopy(fileNames: fileNames, folder: folder) {
                case .ready:
                    executeCopyFiles()

                case let .needsExport(names):
                    sidecarsNeedingExport = names

                case let .writeFailed(failures):
                    sidecarWriteFailures = failures
                }
            } catch is CancellationError {
                startupErrorMessage = "Writing sidecars was stopped. Nothing was copied."
            } catch {
                startupErrorMessage = "Ratings could not be written to XMP sidecars, so nothing was copied. \(error.localizedDescription)"
            }
        }
    }

    private var fileNamesToCopy: [String] {
        copyKeepers
            ? catalogController.extractKeeperFileNames()
            : catalogController.extractRatedfilenames(copyratedfiles)
    }

    private func executeCopyFiles() {
        startupErrorMessage = nil
        let names = fileNamesToCopy
        let source = catalog.selectedSource?.url

        let configuration = SynchronizeConfiguration()
        let xmp = xmp

        executionManager = ExecuteCopyFiles(
            configuration: configuration,
            dryrun: dryrun,
            rating: copyratedfiles,
            copyKeepers: copyKeepers,
            sidecarNames: copySidecars ? { xmp.existingSidecarNames(for: $0, in: $1) } : nil,
            catalogController: catalogController,
            bookmarkStore: bookmarkStore,
        )

        executionManager?.onCompletion = { result in
            handleCompletion(result: result)
            if let source {
                ratings.cullingModel.recordCopy(
                    result, names: names, reviewEnded: burstWorkflow.hasReviewedEveryBurst, in: source,
                )
            }
        }

        guard let executionManager else { return }

        switch executionManager.startCopyFiles() {
        case .success:
            copyFilesinProgress = true

        case let .failure(failure):
            copyFilesinProgress = false
            startupErrorMessage = failure.localizedDescription
            self.executionManager = nil
        }
    }

    private func handleCompletion(result: CopyDataResult) {
        var configuration = SynchronizeConfiguration()
        configuration.localCatalog = result.operation.sourceURL.path
        configuration.offsiteCatalog = result.operation.destinationURL.path

        copyFilesinProgress = false

        remoteDataNumbers = RemoteDataNumbers(
            stringoutputfromrsync: result.output,
            config: configuration,
        )

        if let viewOutput = result.viewOutput {
            remoteDataNumbers?.outputfromrsync = viewOutput
        }
        remoteDataNumbers?.diagnostics = result.diagnostics

        executionManager = nil
        completedResult = result
        showResult = true
    }

    private func closeExecutionManager() {
        executionManager?.close()
        executionManager = nil
        copyFilesinProgress = false
    }

    private var startupErrorIsPresented: Binding<Bool> {
        Binding(
            get: { startupErrorMessage != nil },
            set: { newValue in
                if !newValue {
                    startupErrorMessage = nil
                }
            },
        )
    }
}

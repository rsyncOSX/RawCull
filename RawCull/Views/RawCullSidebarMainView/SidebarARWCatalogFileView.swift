import SwiftUI

struct SidebarARWCatalogFileView: View {
    @Environment(\.openWindow) var openWindow
    private var settings: SettingsViewModel {
        SettingsViewModel.shared
    }

    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(WorkspacePresentationModel.self) private var presentation
    @Environment(FileOperationsModel.self) private var fileOperations
    @Environment(RawCullSimilarityFeature.self) private var similarityFeature
    @Binding var selectedSource: ARWSourceCatalog?

    @Binding var scanning: Bool
    @Binding var creatingThumbnails: Bool

    @Binding var nsImage: NSImage?
    @Binding var cgImage: CGImage?

    let isSorting: Bool

    var body: some View {
        if selectedSource == nil {
            // Empty State when no catalog is selected
            ContentUnavailableView {
                Label {
                    Text("No Catalog Selected")
                } icon: {
                    addCatalogIcon
                }
            } description: {
                Text("Select a folder to start culling your photos.")
            } actions: {
                addCatalogButton
            }
        } else if scanning {
            ProgressView("Scanning images: \(catalog.scanDiscoveredCount)")
        } else if catalog.files.isEmpty {
            ContentUnavailableView {
                Label {
                    Text("No Files Found")
                } icon: {
                    addCatalogIcon
                }
            } description: {
                Text("This folder has no RAW images. Try a different folder.")
            } actions: {
                addCatalogButton
            }
        } else if files.isEmpty {
            ContentUnavailableView {
                Label("No Matching Files", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("The catalog contains RAW images, but none match the current filters.")
            }
        } else {
            ZStack {
                VStack(alignment: .leading) {
                    HStack {
                        ConditionalGlassButton(
                            systemImage: "trash",
                            text: "Clear",
                            helpText: "Clear rated files",
                        ) {
                            presentation.alertType = .clearRatedFiles
                            presentation.showingAlert = true
                        }
                        .disabled(catalog.isCreatingThumbnails)

                        LoupeSortBadge(status: sortStatus)
                    }
                    .padding()

                    Group {
                        // Default start show all thumbnails vertical on the
                        // left side. If verticalimage == false then show ARW
                        // files in a table view

                        ImageTableVerticalView()
                    }
                    .frame(width: thumbnailSizeGrid + 20)
                    .fixedSize(horizontal: true, vertical: false)

                    if creatingThumbnails {
                        ProgressCount(
                            completed: fileOperations.fileOperationCompleted,
                            total: fileOperations.fileOperationTotal,
                            estimatedSeconds: fileOperations.fileOperationEstimatedSeconds,
                            statusText: progressStatusText,
                        )
                    }
                }

                if isSorting {
                    HStack {
                        ProgressView()
                            .fixedSize()

                        Text("Sorting files…")
                            .font(.title)
                            .foregroundColor(Color.green)
                    }
                    .padding()
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.gray.opacity(0.3), lineWidth: 1),
                    )
                }
            }
        }
    }

    /// The folder icon opens the picker too, like the button below it.
    private var addCatalogIcon: some View {
        Button {
            presentation.isShowingPicker = true
        } label: {
            Image(systemName: "folder.badge.plus")
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.accentColor)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Add Catalog…")
        .accessibilityLabel("Add Catalog")
        .accessibilityHint("Opens the folder picker to select a catalog.")
    }

    private var addCatalogButton: some View {
        Button("Add Catalog…") {
            presentation.isShowingPicker = true
        }
        .accessibilityHint("Opens the folder picker to select a catalog.")
    }

    var files: [FileItem] {
        catalog.filteredFiles
    }

    var thumbnailSizeGrid: CGFloat {
        CGFloat(settings.thumbnailSizeGrid)
    }

    private var progressStatusText: String {
        if catalog.currentScanAndCreateThumbnailsActor != nil {
            return "Creating Thumbnails"
        }
        if fileOperations.currentScanAndExtractJPGsActor != nil {
            return "Caching JPGs"
        }
        return "Extracting JPGs"
    }

    private var sortStatus: LoupeSortStatus {
        if similarityFeature.isSimilaritySortingActive {
            return .similarity
        }
        return .name
    }
}

private enum LoupeSortStatus {
    case name
    case similarity

    var title: LocalizedStringResource {
        switch self {
        case .name: "Name"
        case .similarity: "Similarity"
        }
    }

    var systemImage: String {
        switch self {
        case .name: "textformat"
        case .similarity: "photo.stack"
        }
    }

    var helpText: LocalizedStringResource {
        switch self {
        case .name: "Images are sorted by name"
        case .similarity: "Images are sorted by similarity"
        }
    }
}

private struct LoupeSortBadge: View {
    let status: LoupeSortStatus

    var body: some View {
        Label {
            Text(status.title)
        } icon: {
            Image(systemName: status.systemImage)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
        }
        .help(Text(status.helpText))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Image sorting")
        .accessibilityValue(Text(status.helpText))
    }
}

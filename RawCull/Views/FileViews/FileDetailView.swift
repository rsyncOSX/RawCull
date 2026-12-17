import SwiftUI

struct FileDetailView: View {
    @Environment(\.openWindow) var openWindow
    @Environment(CatalogWorkspace.self) private var catalog
    @Environment(WorkspaceNavigationModel.self) private var navigation
    let semanticSearchFeature: RawCullSemanticSearchFeature
    let aiSettingsModel: RawCullAISettingsModel

    @Binding var cgImage: CGImage?
    @Binding var nsImage: NSImage?
    @Binding var selectedFileID: UUID?

    let file: FileItem?

    var body: some View {
        content
    }

    var files: [FileItem] {
        catalog.filteredFiles
    }

    @ViewBuilder
    private var content: some View {
        if let file {
            VStack(spacing: 20) {
                LoupeMainImageView(
                    url: file.url,
                    file: file,
                    semanticSearchFeature: semanticSearchFeature,
                )
            }
            .padding()
            .onTapGesture(count: 2) {
                guard let selectedID = selectedFileID,
                      files.contains(where: { $0.id == selectedID }) else { return }
                navigation.openZoomOverlay()
            }
        } else {
            emptyState
        }
    }

    private var emptyState: some View {
        ZStack {
            Color(red: 0.118, green: 0.106, blue: 0.094)
                .ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.71, green: 0.55, blue: 0.39).opacity(0.10), .clear],
                center: UnitPoint(x: 0.3, y: 0.4),
                startRadius: 0,
                endRadius: 400,
            )
            .ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.31, green: 0.39, blue: 0.55).opacity(0.08), .clear],
                center: UnitPoint(x: 0.75, y: 0.7),
                startRadius: 0,
                endRadius: 380,
            )
            .ignoresSafeArea()
            grainOverlay
                .ignoresSafeArea()

            // Equal space above and below keeps the opening text centred with or without the summary.
            VStack(spacing: 0) {
                Color.clear
                    .frame(maxHeight: .infinity)

                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .padding(.bottom, 22)

                Text("Ready when you are.")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.bottom, 7)

                Text("Select a catalog of RAW-files to begin culling.")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.secondary.opacity(0.7))

                Group {
                    if catalog.selectedSource == nil {
                        OpeningSummaryView(aiSettingsModel: aiSettingsModel)
                            .padding(.top, 32)
                            .padding([.horizontal, .bottom], 16)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }

    var grainOverlay: some View {
        Canvas { context, size in
            var rng = SystemRandomNumberGenerator()
            for _ in 0 ..< Int(size.width * size.height * 0.015) {
                let x = CGFloat.random(in: 0 ..< size.width, using: &rng)
                let y = CGFloat.random(in: 0 ..< size.height, using: &rng)
                let opacity = Double.random(in: 0.01 ... 0.045, using: &rng)
                context.fill(
                    Path(CGRect(x: x, y: y, width: 1, height: 1)),
                    with: .color(.white.opacity(opacity)),
                )
            }
        }
        .allowsHitTesting(false)
        .blendMode(.screen)
    }
}

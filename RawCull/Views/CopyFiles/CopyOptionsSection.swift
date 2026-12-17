import SwiftUI

struct CopyOptionsSection: View {
    @Binding var copyKeepers: Bool
    @Binding var copyratedfiles: Int
    @Binding var dryrun: Bool
    @Binding var copySidecars: Bool
    @Binding var writeSidecarsFirst: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Copy Options")
                .font(.headline)
                .foregroundStyle(.secondary)

            Picker("Copy", selection: $copyKeepers) {
                Text("All keepers").tag(true)
                Text("By minimum rating").tag(false)
            }
            .pickerStyle(.segmented)
            .fixedSize()

            if copyKeepers {
                Text("Photos marked with P or rated 2 stars or more.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                RatingPickerSection(rating: $copyratedfiles)
            }

            HStack(spacing: 8) {
                ToggleViewDefault(text: "Dry run", binding: $dryrun)
                if dryrun {
                    Label("No files will be copied", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Copy XMP sidecars with the RAW files", isOn: $copySidecars)
                    Toggle("Write changed ratings to sidecars before copying", isOn: $writeSidecarsFirst)
                    Text("Writing is skipped in a dry run. If a sidecar conflicts or is newer, Copy stops and opens Export.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("XMP Sidecars").bold()
            }
        }
    }
}

import SwiftUI
import BloomCore

/// What hovering a chip shows: that one reference, whole.
struct WorkspaceReferenceCard: View {
    let reference: WorkspaceReference

    private static let minWidth: CGFloat = 220
    private static let maxWidth: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingTight) {
            Label(reference.title, systemImage: WorkspaceReferenceSymbol.name(for: reference))
                .font(Typo.captionEmphasis)
            if let address = reference.url {
                Text(address)
                    .font(Typo.micro)
                    .foregroundStyle(Palette.link)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            if !reference.detail.isEmpty {
                Text(reference.detail)
                    .font(Typo.micro)
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(Metrics.spacingWide)
        .frame(minWidth: Self.minWidth, maxWidth: Self.maxWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

import SwiftUI

/// Shows KlyxSign's own name, artwork and published feed before optional compatibility links.
struct KlyxSourceIdentityCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityLabel("KlyxSign logo")

            VStack(alignment: .leading, spacing: 6) {
                Text(Klyx.displayName)
                    .font(.headline)
                Text("Official KlyxSign source feed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(Klyx.sourceFeedURL)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let feedURL = URL(string: Klyx.sourceFeedURL) {
                    Link(destination: feedURL) {
                        Label("Open source.json", systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.semibold))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.quaternary, lineWidth: 1))
    }
}

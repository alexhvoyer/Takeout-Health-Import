import SwiftUI

/// Multi-select grid of HealthData categories with Select-all / Select-none
/// quick actions. Backed by a `Set<HealthDataCategory>` binding.
struct DataCategorySection: View {
    @Binding var enabled: Set<HealthDataCategory>
    var tint: Color = .pink

    private let columns: [GridItem] = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Data categories")
                        .font(.subheadline.weight(.semibold))
                    Text("Pick what to include. Tap a tile to toggle.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("Select all") { enabled = HealthDataCategory.allEnabled }
                    Button("Select none") { enabled = [] }
                } label: {
                    Label("Edit", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .foregroundStyle(tint)
                }
                .menuStyle(.borderlessButton)
            }

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(HealthDataCategory.allCases) { category in
                    tile(for: category)
                }
            }
        }
    }

    private func tile(for category: HealthDataCategory) -> some View {
        let isOn = enabled.contains(category)
        let categoryColor = Color(red: category.tint.r,
                                   green: category.tint.g,
                                   blue: category.tint.b)
        return Button {
            if isOn { enabled.remove(category) } else { enabled.insert(category) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: category.systemImage)
                    .foregroundStyle(categoryColor)
                    .frame(width: 18)
                Text(category.displayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? tint : .secondary)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isOn ? categoryColor.opacity(0.10) : Color.gray.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(isOn ? categoryColor.opacity(0.35) : Color.clear,
                                    lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category.displayName)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

import SwiftUI

// MARK: - Risk badge

struct RiskBadge: View {
    let risk: RiskLevel

    var body: some View {
        Text(risk.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(risk.tint.opacity(0.16), in: Capsule())
            .foregroundStyle(risk.tint)
            .help(risk.explanation)
            .accessibilityLabel("Risk level: \(risk.label). \(risk.explanation)")
    }
}

extension RiskLevel {
    var tint: Color {
        switch self {
        case .safe: return .green
        case .caution: return .orange
        case .review: return .red
        }
    }
}

// MARK: - Tri-state checkbox

/// A checkbox that can also show a mixed state, used for section headers where
/// only some rows are selected.
struct TriStateCheckbox: View {
    let isOn: Bool
    let isMixed: Bool
    let action: (Bool) -> Void

    var body: some View {
        Button {
            // A mixed selection resolves to "select everything" on first click.
            action(isMixed ? true : !isOn)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(isOn || isMixed ? Color.accentColor : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isMixed ? "Partially selected" : (isOn ? "Selected" : "Not selected"))
    }

    private var symbol: String {
        if isMixed { return "minus.square.fill" }
        return isOn ? "checkmark.square.fill" : "square"
    }
}

// MARK: - Capacity bar

struct CapacityBar: View {
    let capacity: SystemAccess.VolumeCapacity
    /// Space that would come back if the user cleaned the current selection.
    let reclaimable: Int64

    private var reclaimableFraction: Double {
        guard capacity.total > 0 else { return 0 }
        return min(1 - capacity.usedFraction, Double(reclaimable) / Double(capacity.total))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)

                    Capsule()
                        .fill(Color.accentColor.gradient)
                        .frame(width: proxy.size.width * capacity.usedFraction)

                    // Sits directly after the used portion, previewing the gain.
                    Capsule()
                        .fill(Color.green.gradient)
                        .frame(width: proxy.size.width * reclaimableFraction)
                        .offset(x: proxy.size.width * capacity.usedFraction)
                }
            }
            .frame(height: 8)

            HStack(spacing: 4) {
                Text(capacity.used.formatted(.byteCount(style: .file)))
                    .fontWeight(.medium)
                Text("used of")
                Text(capacity.total.formatted(.byteCount(style: .file)))
                Spacer()
                if reclaimable > 0 {
                    Label(
                        "\(reclaimable.formatted(.byteCount(style: .file))) selected",
                        systemImage: "arrow.down.circle.fill"
                    )
                    .foregroundStyle(.green)
                    .fontWeight(.medium)
                } else {
                    Text("\(capacity.available.formatted(.byteCount(style: .file))) free")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Full Disk Access banner

struct FullDiskAccessBanner: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.title3)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("Limited access")
                    .font(.subheadline.weight(.semibold))
                Text("Without Full Disk Access some caches and logs cannot be measured or removed, and totals will read low.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button("Open Settings…") {
                SystemAccess.openFullDiskAccessSettings()
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.orange.opacity(0.25))
        )
    }
}

// MARK: - Empty state

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

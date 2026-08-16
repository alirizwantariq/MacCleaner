import SwiftUI

/// One target rendered as a collapsible group.
struct TargetSectionView: View {
    let section: TargetSection
    let engine: CleanerEngine

    @State private var isExpanded = false

    private var target: CleanupTarget { section.target }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if isExpanded {
                Divider().padding(.leading, 44)
                ForEach(section.items) { item in
                    ItemRow(item: item, engine: engine)
                }
                footnotes
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.06))
        )
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            TriStateCheckbox(
                isOn: section.isFullySelected,
                isMixed: section.isPartiallySelected
            ) { selected in
                engine.setSelected(selected, targetID: target.id)
            }
            .disabled(section.items.isEmpty)

            Image(systemName: target.icon)
                .font(.system(size: 15))
                .foregroundStyle(target.risk.tint)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(target.name).font(.headline)
                    RiskBadge(risk: target.risk)
                    if target.disposition == .permanent {
                        Label("Permanent", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .help("Items here are removed outright — they are already in the Trash.")
                    }
                }
                Text(target.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(section.totalSize.formatted(.byteCount(style: .file)))
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                Text(itemCountLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if !section.items.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { isExpanded.toggle() }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse \(target.name)" : "Expand \(target.name)")
            }
        }
        .padding(12)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !section.items.isEmpty else { return }
            withAnimation(.snappy(duration: 0.18)) { isExpanded.toggle() }
        }
    }

    private var itemCountLabel: String {
        if section.items.isEmpty {
            return section.accessDenied ? "No access" : "Empty"
        }
        let selected = section.selectedCount
        return "\(selected)/\(section.items.count) selected"
    }

    // MARK: - Footnotes

    @ViewBuilder
    private var footnotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if section.hiddenCount > 0 {
                note(
                    "\(section.hiddenCount) smaller item\(section.hiddenCount == 1 ? "" : "s") "
                        + "(\(section.hiddenSize.formatted(.byteCount(style: .file)))) not listed",
                    icon: "eye.slash"
                )
            }
            if section.accessDenied {
                note("Some entries could not be read — Full Disk Access is required", icon: "lock.fill")
            }
            if target.requiresAdmin {
                note("Removing these may need an administrator password", icon: "person.badge.key.fill")
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func note(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Item row

struct ItemRow: View {
    let item: CleanableItem
    let engine: CleanerEngine

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            Toggle(
                "",
                isOn: Binding(
                    get: { item.isSelected },
                    set: { engine.setSelected($0, itemID: item.id) }
                )
            )
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let modified = item.modified {
                    Text("Modified \(modified.formatted(.relative(presentation: .named)))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 8)

            if isHovering {
                Button {
                    SystemAccess.reveal(item.url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal \(item.name) in Finder")
            }

            Text(item.size.formatted(.byteCount(style: .file)))
                .font(.system(size: 12, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 66, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .help(item.url.path)
    }
}

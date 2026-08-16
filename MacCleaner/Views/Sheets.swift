import SwiftUI

// MARK: - Confirmation

/// Shown before anything is removed, so the destructive step is always a
/// deliberate second action rather than a single click.
struct ConfirmCleanSheet: View {
    let items: [CleanableItem]
    let targetsByID: [String: CleanupTarget]
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    private var permanentItems: [CleanableItem] {
        items.filter { targetsByID[$0.targetID]?.disposition == .permanent }
    }

    private var riskyItems: [CleanableItem] {
        items
            .filter { (targetsByID[$0.targetID]?.risk ?? .safe) > .safe }
            .sorted { $0.size > $1.size }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary

                    if !permanentItems.isEmpty {
                        permanentWarning
                    }

                    if !riskyItems.isEmpty {
                        riskyList
                    }
                }
                .padding(16)
            }

            Divider()
            footer
        }
        .frame(width: 540, height: 480)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.white, Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("Clean \(totalSize.formatted(.byteCount(style: .file)))?")
                    .font(.title3.weight(.semibold))
                Text("\(items.count) item\(items.count == 1 ? "" : "s") selected")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            let trashCount = items.count - permanentItems.count

            if trashCount > 0 {
                summaryRow(
                    icon: "arrow.uturn.backward.circle.fill",
                    tint: .green,
                    title: "\(trashCount) item\(trashCount == 1 ? "" : "s") move to the Trash",
                    detail: "Recoverable until you empty the Trash."
                )
            }

            if !permanentItems.isEmpty {
                summaryRow(
                    icon: "xmark.circle.fill",
                    tint: .red,
                    title: "\(permanentItems.count) item\(permanentItems.count == 1 ? "" : "s") are removed permanently",
                    detail: "These are already in the Trash, so there is nowhere further to move them."
                )
            }
        }
    }

    private func summaryRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var permanentWarning: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text("Permanent removals cannot be undone. Check the list below before continuing.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var riskyList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Needs your attention")
                .font(.subheadline.weight(.semibold))
            Text("These are not routine caches. Confirm you do not need them.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                ForEach(riskyItems.prefix(50)) { item in
                    HStack(spacing: 8) {
                        if let risk = targetsByID[item.targetID]?.risk {
                            RiskBadge(risk: risk)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(item.url.path)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer(minLength: 8)
                        Text(item.size.formatted(.byteCount(style: .file)))
                            .font(.system(size: 12, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 10)

                    if item.id != riskyItems.prefix(50).last?.id {
                        Divider()
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

            if riskyItems.count > 50 {
                Text("and \(riskyItems.count - 50) more…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(permanentItems.isEmpty ? "Move to Trash" : "Clean Now", action: onConfirm)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(permanentItems.isEmpty ? .accentColor : .red)
        }
        .padding(16)
    }
}

// MARK: - Report

/// Shown after a clean run. Reports what actually happened, including anything
/// that was skipped — silence about failures would be worse than the failures.
struct CleanReportSheet: View {
    let report: CleanReport
    let onDismiss: () -> Void

    private var recovered: Int64 {
        max(report.measuredSpaceRecovered, report.bytesFreed)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    counts
                    if !report.failures.isEmpty { failureList }
                }
                .padding(16)
            }

            Divider()

            HStack {
                if !report.permissionFailures.isEmpty {
                    Button("Open Full Disk Access…") {
                        SystemAccess.openFullDiskAccessSettings()
                    }
                }
                Spacer()
                Button("Done", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 540, height: 460)
    }

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: report.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.white, report.failures.isEmpty ? Color.green : Color.orange)

            Text(recovered.formatted(.byteCount(style: .file)))
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .monospacedDigit()

            Text(report.wasCancelled ? "recovered before stopping" : "recovered")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private var counts: some View {
        VStack(alignment: .leading, spacing: 8) {
            if report.trashedCount > 0 {
                Label(
                    "\(report.trashedCount) moved to the Trash",
                    systemImage: "arrow.uturn.backward.circle.fill"
                )
                .foregroundStyle(.green)
            }
            if report.permanentlyRemovedCount > 0 {
                Label(
                    "\(report.permanentlyRemovedCount) removed permanently",
                    systemImage: "xmark.circle.fill"
                )
                .foregroundStyle(.red)
            }
            if report.failures.isEmpty && report.removedCount == 0 {
                Label("Nothing was removed", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }

    private var failureList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Skipped \(report.failures.count) item\(report.failures.count == 1 ? "" : "s")")
                .font(.subheadline.weight(.semibold))

            if !report.blockedFailures.isEmpty {
                Text("Items blocked by a safety check were never at risk — the app refused to touch them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                ForEach(report.failures) { failure in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: failure.kind.icon)
                            .foregroundStyle(failure.kind.tint)
                            .font(.caption)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(failure.name)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(failure.reason)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 10)

                    if failure.id != report.failures.last?.id { Divider() }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

extension CleanFailure.Kind {
    var icon: String {
        switch self {
        case .permissionDenied: return "lock.fill"
        case .blockedBySafetyCheck: return "shield.fill"
        case .fileSystemError: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .permissionDenied: return .orange
        case .blockedBySafetyCheck: return .blue
        case .fileSystemError: return .red
        }
    }
}

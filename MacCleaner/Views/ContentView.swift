import SwiftUI

struct ContentView: View {
    @State private var engine = CleanerEngine()
    @State private var isShowingConfirmation = false
    @State private var isShowingReport = false
    @State private var lastReport: CleanReport?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            actionBar
        }
        .frame(minWidth: 720, minHeight: 520)
        .task { await engine.refreshSystemState() }
        .sheet(isPresented: $isShowingConfirmation) {
            ConfirmCleanSheet(
                items: engine.selectedItems,
                targetsByID: engine.targetsByID,
                onCancel: { isShowingConfirmation = false },
                onConfirm: {
                    isShowingConfirmation = false
                    Task { await performClean() }
                }
            )
        }
        .sheet(isPresented: $isShowingReport) {
            if let lastReport {
                CleanReportSheet(report: lastReport) { isShowingReport = false }
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MacCleaner")
                        .font(.title2.weight(.bold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                scanButton
            }

            CapacityBar(capacity: engine.capacity, reclaimable: engine.selectedSize)
        }
        .padding(16)
    }

    private var subtitle: String {
        if let date = engine.lastScanDate {
            return "Last scanned \(date.formatted(.relative(presentation: .named)))"
        }
        return "\(TargetCatalog.all.count) locations known — nothing scanned yet"
    }

    @ViewBuilder
    private var scanButton: some View {
        if engine.phase == .scanning {
            Button(role: .cancel) {
                engine.cancelScan()
            } label: {
                Label("Stop", systemImage: "stop.fill")
                    .frame(minWidth: 70)
            }
            .controlSize(.large)
            .keyboardShortcut(".", modifiers: .command)
        } else {
            Button {
                engine.scan()
            } label: {
                Label(engine.hasResults ? "Rescan" : "Scan", systemImage: "magnifyingglass")
                    .frame(minWidth: 70)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(engine.isBusy)
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if engine.phase == .idle && !engine.hasResults {
            EmptyStateView(
                icon: engine.lastScanDate == nil ? "sparkles.rectangle.stack" : "checkmark.seal",
                title: engine.lastScanDate == nil ? "Ready when you are" : "Nothing to clean",
                message: engine.lastScanDate == nil
                    ? "MacCleaner looks through caches, logs, build artifacts and large files, then lets you choose what goes. Nothing is removed without your confirmation."
                    : "Every location came back empty. Run another scan later."
            )
            .overlay(alignment: .bottom) {
                if !engine.hasFullDiskAccess {
                    FullDiskAccessBanner()
                        .padding(16)
                        .frame(maxWidth: 560)
                }
            }
        } else {
            resultsList
        }
    }

    private var resultsList: some View {
        VStack(spacing: 0) {
            if engine.isBusy { progressStrip }
            if engine.hasResults { listToolbar }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if !engine.hasFullDiskAccess {
                        FullDiskAccessBanner()
                    }

                    ForEach(engine.groupedSections) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            groupHeader(entry)
                            ForEach(entry.sections) { section in
                                TargetSectionView(section: section, engine: engine)
                            }
                        }
                    }

                    if engine.hasResults && engine.groupedSections.isEmpty {
                        Text("No locations match “\(engine.searchText)”.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    }
                }
                .padding(16)
            }
        }
    }

    private func groupHeader(_ entry: SectionGroup) -> some View {
        HStack(spacing: 6) {
            Image(systemName: entry.group.icon)
                .font(.caption)
            Text(entry.group.rawValue.uppercased())
                .font(.caption.weight(.bold))
                .tracking(0.6)
            Text("· \(entry.group.subtitle)")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(entry.totalSize.formatted(.byteCount(style: .file)))
                .font(.caption.weight(.medium))
                .monospacedDigit()
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 2)
    }

    private var progressStrip: some View {
        VStack(spacing: 6) {
            ProgressView(value: engine.progress)
                .progressViewStyle(.linear)
            HStack {
                Text(engine.statusMessage)
                Spacer()
                if !engine.activityDetail.isEmpty {
                    Text(engine.activityDetail)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.4))
    }

    private var listToolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter", text: $engine.searchText)
                    .textFieldStyle(.plain)
                if !engine.searchText.isEmpty {
                    Button {
                        engine.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .frame(maxWidth: 260)

            Spacer()

            Text("\(engine.totalFoundSize.formatted(.byteCount(style: .file))) found")
                .font(.caption)
                .foregroundStyle(.secondary)

            Menu {
                Button("Select Recommended") { engine.selectRecommended() }
                Button("Deselect All") { engine.deselectAll() }
            } label: {
                Label("Selection", systemImage: "checklist")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Action bar

    private var actionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(engine.statusMessage)
                    .font(.callout)
                    .lineLimit(1)
                if engine.selectedCount > 0 {
                    Text("\(engine.selectedCount) item\(engine.selectedCount == 1 ? "" : "s") selected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if engine.phase == .cleaning {
                ProgressView().controlSize(.small)
            }

            Button {
                requestClean()
            } label: {
                Text(cleanButtonTitle)
                    .fontWeight(.semibold)
                    .frame(minWidth: 130)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .tint(engine.selectionIncludesPermanentDeletion ? .red : .accentColor)
            .disabled(engine.selectedCount == 0 || engine.isBusy)
            .keyboardShortcut(.delete, modifiers: .command)
        }
        .padding(16)
    }

    private var cleanButtonTitle: String {
        guard engine.selectedCount > 0 else { return "Clean" }
        return "Clean \(engine.selectedSize.formatted(.byteCount(style: .file)))"
    }

    // MARK: - Actions

    private func requestClean() {
        guard engine.selectedCount > 0 else { return }
        if AppSettings.shared.requireConfirmation {
            isShowingConfirmation = true
        } else {
            Task { await performClean() }
        }
    }

    private func performClean() async {
        let report = await engine.clean()
        lastReport = report
        isShowingReport = true
    }
}

#Preview {
    ContentView()
}

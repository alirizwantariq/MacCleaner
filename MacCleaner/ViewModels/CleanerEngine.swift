import Foundation
import Observation
import OSLog

/// One target's findings, in a form the UI can bind to.
@MainActor
struct TargetSection: Identifiable {
    let target: CleanupTarget
    var items: [CleanableItem]
    var hiddenCount: Int
    var hiddenSize: Int64
    var accessDenied: Bool
    var missing: Bool

    var id: String { target.id }
    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedSize: Int64 { items.filter(\.isSelected).reduce(0) { $0 + $1.size } }
    var selectedCount: Int { items.count(where: \.isSelected) }
    var isFullySelected: Bool { !items.isEmpty && items.allSatisfy(\.isSelected) }
    var isPartiallySelected: Bool { selectedCount > 0 && !isFullySelected }
}

/// Sections belonging to one top-level group.
///
/// A named struct rather than a tuple because `ForEach` needs a key path for
/// identity, and Swift key paths cannot address tuple elements.
@MainActor
struct SectionGroup: Identifiable {
    let group: TargetGroup
    let sections: [TargetSection]

    var id: String { group.rawValue }
    var totalSize: Int64 { sections.reduce(0) { $0 + $1.totalSize } }
}

/// Drives scanning and cleaning, and holds everything the UI renders.
///
/// The class is main-actor isolated; all file system work happens in `nonisolated`
/// helpers reached through `Task`/`TaskGroup`, so published state is only ever
/// mutated on the main actor.
@MainActor
@Observable
final class CleanerEngine {

    enum Phase: Equatable {
        case idle
        case scanning
        case results
        case cleaning
    }

    // MARK: - Observable state

    private(set) var phase: Phase = .idle
    private(set) var sections: [TargetSection] = []
    private(set) var progress: Double = 0
    private(set) var statusMessage = "Ready to scan"
    private(set) var activityDetail = ""
    private(set) var capacity = SystemAccess.VolumeCapacity.unknown
    private(set) var hasFullDiskAccess = true
    private(set) var lastReport: CleanReport?
    private(set) var lastScanDate: Date?

    /// Progress counters kept as state so both the per-target completion handler and
    /// the in-scan activity callback can compose the same status line.
    @ObservationIgnored private var scannedCount = 0
    @ObservationIgnored private var scanTotal = 0

    var searchText: String = ""

    // MARK: - Private state

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let log = Logger(subsystem: "com.alirizwantariq.MacCleaner", category: "engine")
    @ObservationIgnored let targetsByID: [String: CleanupTarget]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var cleanTask: Task<CleanReport, Never>?
    /// itemID → targetID, so an item found by two overlapping targets is kept once.
    @ObservationIgnored private var itemOwner: [String: String] = [:]

    /// `nil` resolves to the shared instance inside the initialiser body — a default
    /// argument of `.shared` would be evaluated in a nonisolated context.
    init(settings: AppSettings? = nil) {
        self.settings = settings ?? .shared
        self.targetsByID = Dictionary(uniqueKeysWithValues: TargetCatalog.all.map { ($0.id, $0) })
    }

    // MARK: - Derived values

    var isBusy: Bool { phase == .scanning || phase == .cleaning }

    var hasResults: Bool { sections.contains { !$0.items.isEmpty } }

    var totalFoundSize: Int64 { sections.reduce(0) { $0 + $1.totalSize } }

    var selectedItems: [CleanableItem] {
        sections.flatMap { $0.items }.filter(\.isSelected)
    }

    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    var selectedCount: Int { selectedItems.count }

    /// Selected items that are not `.safe`, so the confirmation sheet can lead with them.
    var riskySelection: [CleanableItem] {
        selectedItems.filter { (targetsByID[$0.targetID]?.risk ?? .safe) > .safe }
    }

    var selectionIncludesPermanentDeletion: Bool {
        selectedItems.contains { targetsByID[$0.targetID]?.disposition == .permanent }
    }

    var anyAccessDenied: Bool { sections.contains { $0.accessDenied } }

    /// Catalog order, filtered by search text and the user's display preferences.
    var visibleSections: [TargetSection] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()

        return sections.compactMap { section in
            if !settings.showDeveloperTargets, section.target.group == .developer { return nil }
            if settings.hideEmptyTargets, section.items.isEmpty, !section.accessDenied { return nil }

            guard !query.isEmpty else { return section }

            // A match on the target's own name keeps the whole section; otherwise
            // narrow to the matching rows.
            if section.target.name.lowercased().contains(query) { return section }

            let matches = section.items.filter { $0.name.lowercased().contains(query) }
            guard !matches.isEmpty else { return nil }

            var filtered = section
            filtered.items = matches
            return filtered
        }
    }

    var groupedSections: [SectionGroup] {
        let visible = visibleSections
        return TargetGroup.allCases.compactMap { group in
            let matching = visible.filter { $0.target.group == group }
            return matching.isEmpty ? nil : SectionGroup(group: group, sections: matching)
        }
    }

    // MARK: - System state

    func refreshSystemState() async {
        let capacity = await Task.detached { SystemAccess.capacity() }.value
        let access = await Task.detached { SystemAccess.hasFullDiskAccess() }.value
        self.capacity = capacity
        self.hasFullDiskAccess = access
    }

    // MARK: - Scanning

    func scan() {
        guard !isBusy else { return }

        scanTask?.cancel()
        sections = []
        itemOwner = [:]
        progress = 0
        lastReport = nil
        phase = .scanning
        statusMessage = "Scanning…"
        activityDetail = ""

        let targets = TargetCatalog.all
        let threshold = settings.largeFileThresholdBytes
        let total = targets.count

        // An app installed or removed since the last run should be judged fresh.
        AppInventory.resetCache()
        scannedCount = 0
        scanTotal = total

        // Built here rather than inside the task: capturing `self` weakly once in this
        // non-concurrent context avoids re-capturing the task's own capture across a
        // concurrency boundary.
        let activityHandler: @Sendable (String) -> Void = { [weak self] folder in
            // Resolve the weak reference once, here, so the hop to the main actor
            // captures an immutable binding rather than the mutable weak slot.
            guard let self else { return }
            Task { @MainActor in
                self.reportScanActivity(folder)
            }
        }

        scanTask = Task { [weak self] in
            var completed = 0

            await withTaskGroup(of: TargetScanResult.self) { group in
                for target in targets {
                    group.addTask {
                        await DiskScanner.scan(
                            target: target,
                            largeFileThreshold: threshold,
                            onActivity: activityHandler
                        )
                    }
                }

                for await result in group {
                    guard let self else { return }
                    completed += 1
                    self.scannedCount = completed
                    self.integrate(result)
                    // Counting completions keeps the bar monotonic; indexing into the
                    // target list would make it jump around as tasks finish out of order.
                    self.progress = Double(completed) / Double(total)
                    self.activityDetail = "\(completed) of \(total) locations"
                }
            }

            self?.finishScan(cancelled: Task.isCancelled)
        }
    }

    /// Called from the long home-wide walk so the status line keeps moving even while
    /// a single target is still running.
    private func reportScanActivity(_ folder: String) {
        guard phase == .scanning else { return }
        activityDetail = "\(scannedCount) of \(scanTotal) locations · \(folder)"
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    private func integrate(_ result: TargetScanResult) {
        guard let target = targetsByID[result.targetID] else { return }
        let depth = target.root.pathComponents.count

        // Leftover candidates are only real if LaunchServices cannot find an app that
        // claims the identifier. That check needs the main actor, so it happens here
        // rather than in the scanner.
        var incoming = result.items
        if case .orphanedBundles = target.expansion {
            incoming = incoming.filter { item in
                guard let bundleID = item.bundleID else { return false }
                return !AppInventory.isInstalled(bundleID: bundleID)
            }
        }

        var kept: [CleanableItem] = []
        for item in incoming {
            if let ownerID = itemOwner[item.id], let owner = targetsByID[ownerID] {
                let ownerDepth = owner.root.pathComponents.count
                // The more specific target wins: a .dmg in Downloads belongs to
                // "Downloaded Installers", not to the home-wide "Large Files" sweep.
                if ownerDepth >= depth { continue }
                removeItem(id: item.id, fromTarget: ownerID)
            }
            itemOwner[item.id] = target.id
            kept.append(item)
        }

        let section = TargetSection(
            target: target,
            items: kept.sorted { $0.size > $1.size },
            hiddenCount: result.hiddenCount,
            hiddenSize: result.hiddenSize,
            accessDenied: result.accessDenied,
            missing: result.missing
        )

        sections.append(section)
        sections.sort { lhs, rhs in
            let order = TargetCatalog.all
            let lhsIndex = order.firstIndex(of: lhs.target) ?? 0
            let rhsIndex = order.firstIndex(of: rhs.target) ?? 0
            return lhsIndex < rhsIndex
        }
    }

    private func removeItem(id: String, fromTarget targetID: String) {
        guard let index = sections.firstIndex(where: { $0.target.id == targetID }) else { return }
        sections[index].items.removeAll { $0.id == id }
    }

    private func finishScan(cancelled: Bool) {
        phase = hasResults ? .results : .idle
        progress = cancelled ? progress : 1
        lastScanDate = .now
        activityDetail = ""

        if cancelled {
            statusMessage = "Scan cancelled"
        } else if hasResults {
            let total = totalFoundSize.formatted(.byteCount(style: .file))
            statusMessage = "Found \(total) across \(sections.count(where: { !$0.items.isEmpty })) locations"
        } else {
            statusMessage = "Nothing to clean"
        }

        Task { await refreshSystemState() }
    }

    // MARK: - Selection

    func setSelected(_ selected: Bool, itemID: String) {
        for sectionIndex in sections.indices {
            guard let itemIndex = sections[sectionIndex].items.firstIndex(where: { $0.id == itemID }) else {
                continue
            }
            sections[sectionIndex].items[itemIndex].isSelected = selected
            return
        }
    }

    func setSelected(_ selected: Bool, targetID: String) {
        guard let sectionIndex = sections.firstIndex(where: { $0.target.id == targetID }) else { return }
        for itemIndex in sections[sectionIndex].items.indices {
            sections[sectionIndex].items[itemIndex].isSelected = selected
        }
    }

    /// Restores the post-scan default: everything `.safe`, nothing else.
    func selectRecommended() {
        for sectionIndex in sections.indices {
            let recommended = sections[sectionIndex].target.risk.isSelectedByDefault
            for itemIndex in sections[sectionIndex].items.indices {
                sections[sectionIndex].items[itemIndex].isSelected = recommended
            }
        }
    }

    func deselectAll() {
        for sectionIndex in sections.indices {
            for itemIndex in sections[sectionIndex].items.indices {
                sections[sectionIndex].items[itemIndex].isSelected = false
            }
        }
    }

    // MARK: - Cleaning

    @discardableResult
    func clean() async -> CleanReport {
        guard phase == .results else { return CleanReport() }

        let items = selectedItems
        guard !items.isEmpty else { return CleanReport() }

        phase = .cleaning
        progress = 0
        statusMessage = "Removing \(items.count) item\(items.count == 1 ? "" : "s")…"
        log.notice("Cleaning \(items.count, privacy: .public) items")

        let targets = targetsByID

        let task = Task<CleanReport, Never> { [weak self] in
            await Cleaner.clean(items: items, targets: targets) { done, total, name in
                await MainActor.run {
                    guard let self else { return }
                    self.progress = total == 0 ? 1 : Double(done) / Double(total)
                    self.activityDetail = name
                }
            }
        }
        cleanTask = task

        let report = await task.value
        apply(report, attempted: items)
        return report
    }

    func cancelClean() {
        cleanTask?.cancel()
    }

    private func apply(_ report: CleanReport, attempted: [CleanableItem]) {
        let failedIDs = Set(report.failures.map(\.id))
        let removedIDs = Set(attempted.map(\.id)).subtracting(failedIDs)

        for sectionIndex in sections.indices {
            sections[sectionIndex].items.removeAll { removedIDs.contains($0.id) }
        }
        for id in removedIDs { itemOwner.removeValue(forKey: id) }

        lastReport = report
        phase = hasResults ? .results : .idle
        progress = 1
        activityDetail = ""

        let recovered = max(report.measuredSpaceRecovered, report.bytesFreed)
            .formatted(.byteCount(style: .file))

        if report.wasCancelled {
            statusMessage = "Stopped after recovering \(recovered)"
        } else if report.failures.isEmpty {
            statusMessage = "Recovered \(recovered)"
        } else {
            statusMessage = "Recovered \(recovered) — \(report.failures.count) item(s) skipped"
        }

        Task { await refreshSystemState() }
    }
}

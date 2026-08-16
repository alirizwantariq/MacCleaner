import Foundation

/// One removable row.
///
/// `id` is the resolved path rather than a fresh `UUID`, so an item keeps its
/// identity across rescans and duplicates found by two overlapping targets
/// collapse to a single entry instead of being counted twice.
nonisolated struct CleanableItem: Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL
    let size: Int64
    let targetID: String
    let modified: Date?
    let isDirectory: Bool
    /// Set for `.orphanedBundles` rows. The engine uses it to confirm the owning app
    /// really is gone before the row is ever shown.
    let bundleID: String?
    /// When true this row stands for a whole directory, and cleaning it removes the
    /// directory's *contents* rather than the directory itself. Scan roots are never
    /// deleted — see `PathGuard` — so an aggregate row sweeps one level down.
    let isContainerSweep: Bool
    var isSelected: Bool

    init(
        url: URL,
        name: String? = nil,
        size: Int64,
        targetID: String,
        modified: Date? = nil,
        isDirectory: Bool,
        bundleID: String? = nil,
        isContainerSweep: Bool = false,
        isSelected: Bool
    ) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.url = standardized
        self.name = name ?? standardized.lastPathComponent
        self.size = size
        self.targetID = targetID
        self.modified = modified
        self.isDirectory = isDirectory
        self.bundleID = bundleID
        self.isContainerSweep = isContainerSweep
        self.isSelected = isSelected
    }

    /// Depth of the owning target's root, used to resolve duplicates in favour of
    /// the most specific target that found the item.
    func rootDepth(in targets: [String: CleanupTarget]) -> Int {
        targets[targetID]?.root.pathComponents.count ?? 0
    }
}

/// What one target produced.
nonisolated struct TargetScanResult: Sendable {
    let targetID: String
    var items: [CleanableItem]
    /// Bytes below the target's row threshold that were found but not listed.
    var hiddenSize: Int64
    var hiddenCount: Int
    /// True when the scan could not read part of the tree — almost always a
    /// missing Full Disk Access grant or a root-owned directory.
    var accessDenied: Bool
    /// True when the root simply is not present on this machine (no Xcode, no npm…).
    var missing: Bool

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    static func empty(_ targetID: String, missing: Bool = false) -> TargetScanResult {
        TargetScanResult(
            targetID: targetID,
            items: [],
            hiddenSize: 0,
            hiddenCount: 0,
            accessDenied: false,
            missing: missing
        )
    }
}

/// A single item that could not be removed, with a reason fit to show the user.
nonisolated struct CleanFailure: Sendable, Identifiable {
    enum Kind: Sendable {
        case permissionDenied
        case blockedBySafetyCheck
        case fileSystemError
    }

    let id: String
    let name: String
    let path: String
    let kind: Kind
    let reason: String

    var needsAdmin: Bool { kind == .permissionDenied }
}

/// The outcome of a clean run. Every item is accounted for — nothing is silently dropped.
nonisolated struct CleanReport: Sendable {
    var removedCount: Int = 0
    var bytesFreed: Int64 = 0
    var failures: [CleanFailure] = []
    var trashedCount: Int = 0
    var permanentlyRemovedCount: Int = 0
    var freeSpaceBefore: Int64 = 0
    var freeSpaceAfter: Int64 = 0
    var wasCancelled: Bool = false

    var attemptedCount: Int { removedCount + failures.count }
    var permissionFailures: [CleanFailure] { failures.filter { $0.needsAdmin } }
    var blockedFailures: [CleanFailure] { failures.filter { $0.kind == .blockedBySafetyCheck } }

    /// Measured from the volume rather than from the sizes we summed, so the number
    /// shown to the user is what the disk actually reports.
    var measuredSpaceRecovered: Int64 { max(0, freeSpaceAfter - freeSpaceBefore) }
}

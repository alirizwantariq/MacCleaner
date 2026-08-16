import Foundation
import OSLog

/// Mutable flag shared with the enumerator's escaping error handler.
///
/// Written only from the single thread walking a given tree, so the unchecked
/// conformance is sound; it exists because `FileManager`'s error handler escapes
/// and cannot capture an `inout` local.
nonisolated final class AccessFlag: @unchecked Sendable {
    var denied = false
}

/// Measures what each target holds, off the main actor.
///
/// Every function here is `nonisolated` on purpose: the project compiles with
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so without it this work would be
/// pinned to the main thread and freeze the UI for the length of a scan.
nonisolated enum DiskScanner {

    private static let log = Logger(subsystem: "com.alirizwantariq.MacCleaner", category: "scan")

    private static let sizeKeys: Set<URLResourceKey> = [
        .fileAllocatedSizeKey,
        .totalFileAllocatedSizeKey,
        .fileSizeKey,
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
    ]

    private static let listingKeys: Set<URLResourceKey> = sizeKeys.union([
        .isPackageKey,
        .contentModificationDateKey,
    ])

    // MARK: - Entry point

    /// - Parameter onActivity: called periodically during long walks with a short
    ///   description of where the scan currently is. Fired from a background thread,
    ///   so callers must hop to their own actor.
    static func scan(
        target: CleanupTarget,
        largeFileThreshold: Int64,
        onActivity: (@Sendable (String) -> Void)? = nil
    ) async -> TargetScanResult {
        guard directoryExists(target.root) else {
            return .empty(target.id, missing: true)
        }

        switch target.expansion {
        case .aggregate:
            return aggregateScan(target)
        case .children:
            return childrenScan(target)
        case .largeFiles:
            return largeFileScan(target, threshold: largeFileThreshold, onActivity: onActivity)
        case .matchingFiles(let extensions):
            return matchingFileScan(target, extensions: extensions)
        case .orphanedBundles:
            return orphanedBundleScan(target)
        }
    }

    // MARK: - Expansion strategies

    /// One row for the whole directory. Cleaning it sweeps its contents; the
    /// directory itself is left in place.
    private static func aggregateScan(_ target: CleanupTarget) -> TargetScanResult {
        let flag = AccessFlag()
        let size = recursiveSize(of: target.root, flag: flag)
        var result = TargetScanResult.empty(target.id)
        result.accessDenied = flag.denied

        guard size > 0 else { return result }

        result.items = [
            CleanableItem(
                url: target.root,
                name: target.name,
                size: size,
                targetID: target.id,
                modified: modificationDate(of: target.root),
                isDirectory: true,
                isContainerSweep: true,
                isSelected: target.risk.isSelectedByDefault
            )
        ]
        return result
    }

    /// One row per direct child, so the user can keep some and drop others.
    private static func childrenScan(_ target: CleanupTarget) -> TargetScanResult {
        var result = TargetScanResult.empty(target.id)
        let flag = AccessFlag()

        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(
                at: target.root,
                includingPropertiesForKeys: Array(listingKeys),
                options: []
            )
        } catch {
            log.notice("Cannot list \(target.root.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            result.accessDenied = isPermissionError(error)
            return result
        }

        for child in contents {
            if Task.isCancelled { break }

            // A location with its own catalog entry is that entry's business.
            // Skipping it here keeps totals from being counted twice.
            if TargetCatalog.claimedRoots.contains(child.standardizedFileURL.path) { continue }
            guard PathGuard.isRemovable(child, against: target) else { continue }

            let size = entrySize(of: child, flag: flag)
            guard size > 0 else { continue }

            if size < target.minimumRowSize {
                result.hiddenCount += 1
                result.hiddenSize += size
                continue
            }

            result.items.append(
                CleanableItem(
                    url: child,
                    size: size,
                    targetID: target.id,
                    modified: modificationDate(of: child),
                    isDirectory: isDirectory(child),
                    isSelected: target.risk.isSelectedByDefault
                )
            )
        }

        result.accessDenied = flag.denied
        return result
    }

    /// Children named after a bundle identifier. Whether the owning app is actually
    /// gone is decided later, on the main actor — see `CleanerEngine.integrate`.
    private static func orphanedBundleScan(_ target: CleanupTarget) -> TargetScanResult {
        var result = TargetScanResult.empty(target.id)
        let flag = AccessFlag()

        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(
                at: target.root,
                includingPropertiesForKeys: Array(listingKeys),
                options: [.skipsHiddenFiles]
            )
        } catch {
            result.accessDenied = isPermissionError(error)
            return result
        }

        for url in contents {
            if Task.isCancelled { break }

            guard let bundleID = BundleIDParser.parse(url.lastPathComponent) else { continue }
            guard PathGuard.isRemovable(url, against: target) else { continue }

            result.items.append(
                CleanableItem(
                    url: url,
                    size: entrySize(of: url, flag: flag),
                    targetID: target.id,
                    modified: modificationDate(of: url),
                    isDirectory: isDirectory(url),
                    bundleID: bundleID,
                    isSelected: target.risk.isSelectedByDefault
                )
            )
        }

        result.accessDenied = flag.denied
        return result
    }

    /// Files (and self-contained bundles) above the threshold anywhere under the root.
    private static func largeFileScan(
        _ target: CleanupTarget,
        threshold: Int64,
        onActivity: (@Sendable (String) -> Void)?
    ) -> TargetScanResult {
        var result = TargetScanResult.empty(target.id)
        let flag = AccessFlag()
        let rootDepth = target.root.pathComponents.count
        var seen = 0
        var lastReported = ""

        guard let enumerator = FileManager.default.enumerator(
            at: target.root,
            includingPropertiesForKeys: Array(listingKeys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, error in
                if isPermissionError(error) { flag.denied = true }
                return true  // keep walking; one unreadable branch must not end the scan
            }
        ) else {
            return result
        }

        for case let url as URL in enumerator {
            if Task.isCancelled { break }

            // A home-wide walk can spend a long time inside one folder. Reporting the
            // top-level folder every so often keeps the UI from looking stalled,
            // throttled so the callback is not the bottleneck.
            seen += 1
            if let onActivity, seen & 0x1FF == 0 {
                let components = url.pathComponents
                if components.count > rootDepth {
                    let folder = components[rootDepth]
                    if folder != lastReported {
                        lastReported = folder
                        onActivity(folder)
                    }
                }
            }

            guard let values = try? url.resourceValues(forKeys: listingKeys) else { continue }
            if values.isSymbolicLink == true { continue }

            let size: Int64
            if values.isPackage == true, values.isDirectory == true {
                // Report a bundle as a single item rather than skipping it — a 4 GB
                // Xcode.app or Final Cut library is exactly what the user is hunting for.
                size = recursiveSize(of: url, flag: flag)
            } else if values.isRegularFile == true {
                size = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
            } else {
                continue
            }

            guard size >= threshold else { continue }
            guard PathGuard.isRemovable(url, against: target) else { continue }

            result.items.append(
                CleanableItem(
                    url: url,
                    size: size,
                    targetID: target.id,
                    modified: values.contentModificationDate,
                    isDirectory: values.isDirectory == true,
                    // Never pre-selected: these are the user's own files.
                    isSelected: false
                )
            )
        }

        result.accessDenied = flag.denied
        return result
    }

    /// Direct children of the root whose extension is in `extensions`.
    private static func matchingFileScan(_ target: CleanupTarget, extensions: Set<String>) -> TargetScanResult {
        var result = TargetScanResult.empty(target.id)
        let flag = AccessFlag()

        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: target.root,
            includingPropertiesForKeys: Array(listingKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return result
        }

        for url in contents {
            if Task.isCancelled { break }
            guard extensions.contains(url.pathExtension.lowercased()) else { continue }
            guard PathGuard.isRemovable(url, against: target) else { continue }

            let size = entrySize(of: url, flag: flag)
            guard size > 0 else { continue }

            result.items.append(
                CleanableItem(
                    url: url,
                    size: size,
                    targetID: target.id,
                    modified: modificationDate(of: url),
                    isDirectory: isDirectory(url),
                    isSelected: target.risk.isSelectedByDefault
                )
            )
        }

        result.accessDenied = flag.denied
        return result
    }

    // MARK: - Sizing

    static func entrySize(of url: URL, flag: AccessFlag) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: sizeKeys) else { return 0 }
        if values.isSymbolicLink == true { return 0 }
        if values.isDirectory == true { return recursiveSize(of: url, flag: flag) }
        return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
    }

    /// Sum of on-disk allocation for everything under `url`.
    ///
    /// Uses allocated size rather than logical size, so the figure matches the space
    /// the volume actually gets back. Unreadable branches are recorded and skipped
    /// instead of aborting the walk.
    static func recursiveSize(of url: URL, flag: AccessFlag) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(sizeKeys),
            options: [],
            errorHandler: { _, error in
                if isPermissionError(error) { flag.denied = true }
                return true
            }
        ) else {
            return 0
        }

        var total: Int64 = 0
        var checkCounter = 0

        for case let fileURL as URL in enumerator {
            // Cancellation is checked periodically rather than per file: reading the
            // flag is cheap but not free, and these loops run into the millions.
            checkCounter += 1
            if checkCounter & 0x3FF == 0, Task.isCancelled { break }

            guard let values = try? fileURL.resourceValues(forKeys: sizeKeys) else { continue }
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
        }

        return total
    }

    // MARK: - Small helpers

    static func directoryExists(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return exists && isDir.boolValue
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func modificationDate(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func isPermissionError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            return nsError.code == NSFileReadNoPermissionError
                || nsError.code == NSFileWriteNoPermissionError
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(EACCES) || nsError.code == Int(EPERM)
        }
        return false
    }
}

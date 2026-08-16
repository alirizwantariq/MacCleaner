import Foundation
import OSLog

/// Performs removals. The only place in the app that deletes anything.
///
/// Two rules hold for every path that reaches the file system here:
/// 1. It has passed `PathGuard.validate(_:against:)` immediately beforehand — not
///    at scan time, so a directory that changed underneath us is re-checked.
/// 2. It goes to the Trash unless its target is explicitly `.permanent`, which only
///    the Trash target itself is.
nonisolated enum Cleaner {

    private static let log = Logger(subsystem: "com.alirizwantariq.MacCleaner", category: "clean")

    static func clean(
        items: [CleanableItem],
        targets: [String: CleanupTarget],
        progress: @escaping @Sendable (Int, Int, String) async -> Void
    ) async -> CleanReport {

        var report = CleanReport()
        report.freeSpaceBefore = SystemAccess.availableBytes()

        let total = items.count

        for (index, item) in items.enumerated() {
            if Task.isCancelled {
                report.wasCancelled = true
                break
            }

            await progress(index, total, item.name)

            guard let target = targets[item.targetID] else {
                report.failures.append(
                    CleanFailure(
                        id: item.id,
                        name: item.name,
                        path: item.url.path,
                        kind: .blockedBySafetyCheck,
                        reason: "No catalog entry owns this item."
                    )
                )
                continue
            }

            if item.isContainerSweep {
                sweepContents(of: item, target: target, into: &report)
            } else {
                removeSingle(item, target: target, into: &report)
            }
        }

        await progress(total, total, "")
        report.freeSpaceAfter = SystemAccess.availableBytes()

        log.notice(
            """
            Clean finished: \(report.removedCount, privacy: .public) removed, \
            \(report.failures.count, privacy: .public) failed, \
            \(report.measuredSpaceRecovered, privacy: .public) bytes recovered
            """
        )

        return report
    }

    // MARK: - Removal paths

    private static func removeSingle(
        _ item: CleanableItem,
        target: CleanupTarget,
        into report: inout CleanReport
    ) {
        do {
            let validated = try PathGuard.validate(item.url, against: target)
            try dispose(validated, disposition: target.disposition)

            report.removedCount += 1
            report.bytesFreed += item.size
            switch target.disposition {
            case .trash: report.trashedCount += 1
            case .permanent: report.permanentlyRemovedCount += 1
            }
        } catch let violation as GuardViolation {
            log.error("Blocked: \(violation.explanation, privacy: .public)")
            report.failures.append(
                CleanFailure(
                    id: item.id,
                    name: item.name,
                    path: item.url.path,
                    kind: .blockedBySafetyCheck,
                    reason: violation.explanation
                )
            )
        } catch {
            report.failures.append(failure(for: item.id, name: item.name, url: item.url, error: error))
        }
    }

    /// Empties a directory one level down, leaving the directory itself in place.
    ///
    /// Used by aggregate rows. Each child is validated independently, so a symlink
    /// or a protected entry that appeared since the scan is still refused.
    private static func sweepContents(
        of item: CleanableItem,
        target: CleanupTarget,
        into report: inout CleanReport
    ) {
        let children: [URL]
        do {
            children = try FileManager.default.contentsOfDirectory(
                at: item.url,
                includingPropertiesForKeys: nil,
                options: []
            )
        } catch {
            report.failures.append(failure(for: item.id, name: item.name, url: item.url, error: error))
            return
        }

        var removedAll = true
        var firstError: (any Error)?

        for child in children {
            if Task.isCancelled { removedAll = false; break }
            do {
                let validated = try PathGuard.validate(child, against: target)
                try dispose(validated, disposition: target.disposition)
            } catch {
                removedAll = false
                if firstError == nil { firstError = error }
            }
        }

        if removedAll {
            report.removedCount += 1
            report.bytesFreed += item.size
            switch target.disposition {
            case .trash: report.trashedCount += 1
            case .permanent: report.permanentlyRemovedCount += 1
            }
        } else if let firstError {
            if let violation = firstError as? GuardViolation {
                report.failures.append(
                    CleanFailure(
                        id: item.id,
                        name: item.name,
                        path: item.url.path,
                        kind: .blockedBySafetyCheck,
                        reason: violation.explanation
                    )
                )
            } else {
                report.failures.append(
                    failure(for: item.id, name: item.name, url: item.url, error: firstError)
                )
            }
        }
    }

    /// The one and only call into destructive `FileManager` APIs.
    private static func dispose(_ url: URL, disposition: Disposition) throws {
        switch disposition {
        case .trash:
            var resulting: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
            log.notice("Trashed \(url.path, privacy: .public)")
        case .permanent:
            try FileManager.default.removeItem(at: url)
            log.notice("Deleted \(url.path, privacy: .public)")
        }
    }

    // MARK: - Error mapping

    private static func failure(
        for id: String,
        name: String,
        url: URL,
        error: any Error
    ) -> CleanFailure {
        let permission = DiskScanner.isPermissionError(error)
        return CleanFailure(
            id: id,
            name: name,
            path: url.path,
            kind: permission ? .permissionDenied : .fileSystemError,
            reason: permission
                ? "Needs administrator access."
                : error.localizedDescription
        )
    }
}

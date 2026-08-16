import Foundation
import AppKit

/// Disk capacity, permission probing, and the few Finder/System Settings hand-offs
/// the app needs.
nonisolated enum SystemAccess {

    // MARK: - Volume capacity

    nonisolated struct VolumeCapacity: Sendable, Equatable {
        var total: Int64
        var available: Int64

        var used: Int64 { max(0, total - available) }
        var usedFraction: Double {
            guard total > 0 else { return 0 }
            return min(1, max(0, Double(used) / Double(total)))
        }

        static let unknown = VolumeCapacity(total: 0, available: 0)
    }

    static func capacity(for url: URL = URL(fileURLWithPath: NSHomeDirectory())) -> VolumeCapacity {
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return .unknown }

        let total = Int64(values.volumeTotalCapacity ?? 0)
        // `forImportantUsage` accounts for purgeable space, which is what the Finder
        // shows. Fall back to the raw figure when it is unavailable.
        let available = values.volumeAvailableCapacityForImportantUsage
            ?? Int64(values.volumeAvailableCapacity ?? 0)

        return VolumeCapacity(total: total, available: available)
    }

    static func availableBytes() -> Int64 { capacity().available }

    // MARK: - Full Disk Access

    /// Whether the app can read TCC-protected locations.
    ///
    /// `isReadableFile` is not enough: POSIX permissions on these files are
    /// permissive and TCC denies the actual `open(2)`. So we attempt a real read
    /// of one byte and treat a failure as "not granted".
    static func hasFullDiskAccess() -> Bool {
        let probes = [
            NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
        for path in probes {
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            if (try? handle.read(upToCount: 1)) != nil { return true }
            return false
        }
        // Neither probe exists — unusual, but do not nag the user about a grant we
        // cannot verify.
        return true
    }

    @MainActor
    static func openFullDiskAccessSettings() {
        let url = URL(
            string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
        )
        if let url {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Finder

    @MainActor
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

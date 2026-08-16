import Foundation
import AppKit

/// Decides whether a bundle identifier belongs to an app that is still installed.
///
/// This is the half of the leftovers scan that cannot run off the main actor:
/// `NSWorkspace` is the authority on where apps live, and it knows about locations a
/// directory walk would miss — Setapp, `/opt`, anything registered with
/// LaunchServices. The scanner collects candidates; this filters them.
@MainActor
enum AppInventory {

    /// Identifiers already resolved this session. A scan asks about the same handful
    /// of prefixes repeatedly, and each miss is a LaunchServices round trip.
    private static var cache: [String: Bool] = [:]

    /// Bundle identifiers that must never be treated as orphaned, whatever
    /// LaunchServices says. Apple's own daemons and frameworks keep state under these
    /// prefixes without a matching app bundle anywhere.
    private static let neverOrphaned: [String] = [
        "com.apple.",
        "group.com.apple.",
        "com.microsoft.autoupdate",   // updater state outlives individual Office apps
    ]

    static func isInstalled(bundleID: String) -> Bool {
        if neverOrphaned.contains(where: { bundleID.hasPrefix($0) }) { return true }
        if let cached = cache[bundleID] { return cached }

        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
        cache[bundleID] = installed
        return installed
    }

    /// Display name for an installed app, when we can get one.
    static func appName(for bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return FileManager.default.displayName(atPath: url.path)
    }

    /// Cleared before each scan so an app installed or removed since the last run is
    /// judged fresh.
    static func resetCache() {
        cache.removeAll()
    }
}

/// Parsing of directory and file names into bundle identifiers.
///
/// Deliberately strict. Every name that fails these rules is simply skipped, which
/// means a folder called `Google` or `Sublime Text` is never a candidate — we only
/// ever act on names we can positively map to an identifier and then confirm absent.
nonisolated enum BundleIDParser {

    /// Suffixes that wrap an identifier in these directories.
    private static let strippableSuffixes = [
        ".plist", ".savedState", ".binarycookies", ".plist.lockfile",
    ]

    static func parse(_ name: String) -> String? {
        var candidate = name

        for suffix in strippableSuffixes where candidate.hasSuffix(suffix) {
            candidate = String(candidate.dropLast(suffix.count))
            break
        }

        guard isPlausibleBundleID(candidate) else { return nil }
        return candidate
    }

    static func isPlausibleBundleID(_ candidate: String) -> Bool {
        // Hidden files, and anything that is obviously a human-facing folder name.
        guard let first = candidate.first, first.isLetter || first.isNumber else { return false }
        guard !candidate.contains(" ") else { return false }

        let components = candidate.split(separator: ".", omittingEmptySubsequences: false)
        // Require at least three components: `com.vendor.App`. Two-part identifiers
        // exist but are rare, and allowing them would sweep in ordinary folder names
        // like `Backups.backupdb`.
        guard components.count >= 3 else { return false }
        guard components.allSatisfy({ !$0.isEmpty }) else { return false }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        return candidate.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

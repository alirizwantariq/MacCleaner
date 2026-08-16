import Foundation

/// How dangerous it is to remove what a target finds.
///
/// Risk drives the default selection state: only `.safe` targets are pre-selected.
/// Anything that could destroy work the user cannot regenerate stays off until
/// they deliberately turn it on.
nonisolated enum RiskLevel: Int, Sendable, Comparable, CaseIterable {
    /// Regenerated automatically by the OS or a tool. Losing it costs time, not data.
    case safe
    /// Regenerated, but removal has a visible cost — re-downloads, re-indexing,
    /// slower first launch — or it needs admin rights we may not have.
    case caution
    /// May contain the only copy of something. Never selected without an explicit choice.
    case review

    static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var label: String {
        switch self {
        case .safe: return "Safe"
        case .caution: return "Caution"
        case .review: return "Review"
        }
    }

    var explanation: String {
        switch self {
        case .safe: return "Regenerated automatically. Safe to remove."
        case .caution: return "Regenerated, but removal has a cost — re-downloads or slower first launch."
        case .review: return "May contain files you cannot get back. Check each item before removing."
        }
    }

    /// Only fully-safe targets are pre-selected after a scan.
    var isSelectedByDefault: Bool { self == .safe }
}

/// Where a target's contents go when removed.
nonisolated enum Disposition: Sendable {
    /// Moved to the Trash, recoverable until the user empties it. The default.
    case trash
    /// Removed outright. Only valid for items already sitting in the Trash.
    case permanent
}

/// How a target turns into rows in the UI.
nonisolated enum Expansion: Sendable {
    /// One row for the whole directory.
    case aggregate
    /// One row per direct child, so the user can keep some and drop others.
    case children
    /// Walk the tree and list individual files over the size threshold.
    case largeFiles
    /// List files in the directory matching the given extensions.
    case matchingFiles(extensions: Set<String>)
    /// Direct children named after a bundle identifier whose app is no longer
    /// installed. The "is it installed" half is decided by LaunchServices on the
    /// main actor — see `AppInventory` — because the scanner runs off-actor.
    case orphanedBundles
}

/// Top-level grouping in the UI.
nonisolated enum TargetGroup: String, Sendable, CaseIterable, Identifiable {
    case system = "System"
    case developer = "Developer"
    case applications = "Applications"
    case personal = "Personal"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .system: return "gearshape.fill"
        case .developer: return "hammer.fill"
        case .applications: return "app.badge.fill"
        case .personal: return "person.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .system: return "Caches and logs macOS rebuilds on demand"
        case .developer: return "Build artifacts and package manager caches"
        case .applications: return "Leftovers from apps you use"
        case .personal: return "Your own files — review before removing"
        }
    }
}

/// One scannable location, with the metadata needed to present and clean it safely.
nonisolated struct CleanupTarget: Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String
    let group: TargetGroup
    let risk: RiskLevel
    let icon: String
    let expansion: Expansion
    let disposition: Disposition
    /// Absolute, tilde-expanded root. Nothing outside this path may ever be removed by this target.
    let root: URL
    /// Rows smaller than this are folded away rather than cluttering the list.
    let minimumRowSize: Int64
    /// True when the location normally belongs to root and we expect permission failures.
    let requiresAdmin: Bool

    static func == (lhs: CleanupTarget, rhs: CleanupTarget) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    fileprivate init(
        id: String,
        name: String,
        detail: String,
        group: TargetGroup,
        risk: RiskLevel,
        icon: String,
        expansion: Expansion = .aggregate,
        disposition: Disposition = .trash,
        path: String,
        minimumRowSize: Int64 = 1024 * 1024,
        requiresAdmin: Bool = false
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.group = group
        self.risk = risk
        self.icon = icon
        self.expansion = expansion
        self.disposition = disposition
        self.root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        self.minimumRowSize = minimumRowSize
        self.requiresAdmin = requiresAdmin
    }
}

/// The catalog of everything the app knows how to find.
///
/// Adding a location is a matter of appending an entry here — the scanner, the
/// safety checks and the UI all read from this one list.
nonisolated enum TargetCatalog {

    static let all: [CleanupTarget] = system + developer + applications + personal

    // MARK: - System

    private static let system: [CleanupTarget] = [
        CleanupTarget(
            id: "user.caches",
            name: "User Caches",
            detail: "Per-app scratch data in your Library",
            group: .system,
            risk: .safe,
            icon: "shippingbox.fill",
            expansion: .children,
            path: "~/Library/Caches"
        ),
        CleanupTarget(
            id: "user.logs",
            name: "User Logs",
            detail: "Diagnostic logs written by your apps",
            group: .system,
            risk: .safe,
            icon: "doc.text.fill",
            expansion: .children,
            path: "~/Library/Logs",
            minimumRowSize: 128 * 1024
        ),
        CleanupTarget(
            id: "system.caches",
            name: "System Caches",
            detail: "Shared caches — some entries need an admin password",
            group: .system,
            risk: .caution,
            icon: "internaldrive.fill",
            expansion: .children,
            path: "/Library/Caches",
            requiresAdmin: true
        ),
        CleanupTarget(
            id: "system.logs",
            name: "System Logs",
            detail: "Shared logs — some entries need an admin password",
            group: .system,
            risk: .caution,
            icon: "list.bullet.rectangle.fill",
            expansion: .children,
            path: "/Library/Logs",
            minimumRowSize: 128 * 1024,
            requiresAdmin: true
        ),
        CleanupTarget(
            id: "saved.state",
            name: "Saved Application State",
            detail: "Window layouts restored when apps reopen",
            group: .system,
            risk: .caution,
            icon: "macwindow.on.rectangle",
            expansion: .children,
            path: "~/Library/Saved Application State",
            minimumRowSize: 64 * 1024
        ),
    ]

    // MARK: - Developer

    private static let developer: [CleanupTarget] = [
        CleanupTarget(
            id: "xcode.deriveddata",
            name: "Xcode Derived Data",
            detail: "Build products and indexes — Xcode rebuilds these",
            group: .developer,
            risk: .safe,
            icon: "hammer.fill",
            expansion: .children,
            path: "~/Library/Developer/Xcode/DerivedData"
        ),
        CleanupTarget(
            id: "xcode.devicesupport",
            name: "iOS Device Support",
            detail: "Symbols per iOS version — re-downloaded when you reconnect a device",
            group: .developer,
            risk: .caution,
            icon: "iphone.gen3",
            expansion: .children,
            path: "~/Library/Developer/Xcode/iOS DeviceSupport"
        ),
        CleanupTarget(
            id: "xcode.archives",
            name: "Xcode Archives",
            detail: "Shipped builds and their dSYMs — needed to symbolicate crash reports",
            group: .developer,
            risk: .review,
            icon: "archivebox.fill",
            expansion: .children,
            path: "~/Library/Developer/Xcode/Archives"
        ),
        CleanupTarget(
            id: "simulator.caches",
            name: "Simulator Caches",
            detail: "CoreSimulator scratch data",
            group: .developer,
            risk: .safe,
            icon: "square.on.square",
            path: "~/Library/Developer/CoreSimulator/Caches"
        ),
        CleanupTarget(
            id: "cache.homebrew",
            name: "Homebrew Cache",
            detail: "Downloaded bottles and source archives",
            group: .developer,
            risk: .safe,
            icon: "mug.fill",
            path: "~/Library/Caches/Homebrew"
        ),
        CleanupTarget(
            id: "cache.npm",
            name: "npm Cache",
            detail: "Package tarballs cached by npm",
            group: .developer,
            risk: .safe,
            icon: "shippingbox.fill",
            path: "~/.npm/_cacache"
        ),
        CleanupTarget(
            id: "cache.yarn",
            name: "Yarn Cache",
            detail: "Package archives cached by Yarn",
            group: .developer,
            risk: .safe,
            icon: "shippingbox.fill",
            path: "~/Library/Caches/Yarn"
        ),
        CleanupTarget(
            id: "cache.pip",
            name: "pip Cache",
            detail: "Python wheels cached by pip",
            group: .developer,
            risk: .safe,
            icon: "shippingbox.fill",
            path: "~/Library/Caches/pip"
        ),
        CleanupTarget(
            id: "cache.cocoapods",
            name: "CocoaPods Cache",
            detail: "Downloaded pod specs and sources",
            group: .developer,
            risk: .safe,
            icon: "shippingbox.fill",
            path: "~/Library/Caches/CocoaPods"
        ),
        CleanupTarget(
            id: "cache.gradle",
            name: "Gradle Cache",
            detail: "Dependencies and build caches from Gradle",
            group: .developer,
            risk: .safe,
            icon: "shippingbox.fill",
            path: "~/.gradle/caches"
        ),
        CleanupTarget(
            id: "cache.cargo",
            name: "Cargo Registry Cache",
            detail: "Crate archives downloaded by Cargo",
            group: .developer,
            risk: .safe,
            icon: "shippingbox.fill",
            path: "~/.cargo/registry/cache"
        ),
        CleanupTarget(
            id: "cache.gobuild",
            name: "Go Build Cache",
            detail: "Compiled package objects cached by the Go toolchain",
            group: .developer,
            risk: .safe,
            icon: "shippingbox.fill",
            path: "~/Library/Caches/go-build"
        ),
    ]

    // MARK: - Applications

    private static let applications: [CleanupTarget] = [
        CleanupTarget(
            id: "mail.downloads",
            name: "Mail Attachments",
            detail: "Attachments Mail downloaded for preview",
            group: .applications,
            risk: .caution,
            icon: "paperclip",
            expansion: .children,
            path: "~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
            minimumRowSize: 64 * 1024
        ),
        CleanupTarget(
            id: "crash.reports",
            name: "Crash Reports",
            detail: "Diagnostic reports from crashed processes",
            group: .applications,
            risk: .safe,
            icon: "exclamationmark.triangle.fill",
            path: "~/Library/Logs/DiagnosticReports",
            minimumRowSize: 32 * 1024
        ),

        // Leftovers from apps that are no longer installed. Only entries named after
        // a bundle identifier are considered, and only after LaunchServices confirms
        // no installed app claims that identifier — so a folder called "Firefox" or
        // "Google" is never touched, and neither is anything Apple ships.
        CleanupTarget(
            id: "orphan.appsupport",
            name: "Uninstalled App Data",
            detail: "Application Support folders whose app is gone",
            group: .applications,
            risk: .review,
            icon: "questionmark.folder.fill",
            expansion: .orphanedBundles,
            path: "~/Library/Application Support",
            minimumRowSize: 0
        ),
        CleanupTarget(
            id: "orphan.containers",
            name: "Uninstalled App Containers",
            detail: "May hold documents a sandboxed app saved — check before removing",
            group: .applications,
            risk: .review,
            icon: "shippingbox.and.arrow.backward.fill",
            expansion: .orphanedBundles,
            path: "~/Library/Containers",
            minimumRowSize: 0
        ),
        CleanupTarget(
            id: "orphan.preferences",
            name: "Uninstalled App Preferences",
            detail: "Settings files left behind by removed apps",
            group: .applications,
            risk: .review,
            icon: "slider.horizontal.3",
            expansion: .orphanedBundles,
            path: "~/Library/Preferences",
            minimumRowSize: 0
        ),
        CleanupTarget(
            id: "orphan.httpstorages",
            name: "Uninstalled App Web Data",
            detail: "Cookies and local storage from removed apps",
            group: .applications,
            risk: .review,
            icon: "network",
            expansion: .orphanedBundles,
            path: "~/Library/HTTPStorages",
            minimumRowSize: 0
        ),
    ]

    // MARK: - Personal

    private static let personal: [CleanupTarget] = [
        CleanupTarget(
            id: "trash",
            name: "Trash",
            detail: "Emptying is permanent — these files are already discarded",
            group: .personal,
            risk: .review,
            icon: "trash.fill",
            expansion: .children,
            disposition: .permanent,
            path: "~/.Trash",
            minimumRowSize: 0
        ),
        CleanupTarget(
            id: "downloads.installers",
            name: "Downloaded Installers",
            detail: "Disk images and packages in your Downloads folder",
            group: .personal,
            risk: .review,
            icon: "arrow.down.circle.fill",
            expansion: .matchingFiles(extensions: ["dmg", "pkg", "iso", "mpkg"]),
            path: "~/Downloads",
            minimumRowSize: 0
        ),
        CleanupTarget(
            id: "large.files",
            name: "Large Files",
            detail: "Your own documents and media — nothing here is junk by default",
            group: .personal,
            risk: .review,
            icon: "doc.fill",
            expansion: .largeFiles,
            path: "~",
            minimumRowSize: 0
        ),
    ]

    /// Roots owned by a dedicated target, so a broader target scanning the same
    /// parent does not list them a second time.
    ///
    /// Without this, `~/Library/Caches/Homebrew` would be counted once under
    /// "User Caches" and again under "Homebrew Cache", inflating the total.
    static let claimedRoots: Set<String> = {
        var roots = Set<String>()
        for target in all {
            roots.insert(target.root.standardizedFileURL.path)
        }
        return roots
    }()
}

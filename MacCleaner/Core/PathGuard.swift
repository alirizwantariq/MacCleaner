import Foundation

/// Why a path was refused.
nonisolated enum GuardViolation: Error, Sendable, Equatable {
    case escapesRoot(path: String, root: String)
    case isRootItself(path: String)
    case criticalSystemPath(path: String)
    case protectedLocation(path: String)
    case knownFragileCache(path: String)
    case symbolicLink(path: String)
    case volumeRoot(path: String)
    case crossVolume(path: String)
    case unknownTargetRoot(root: String)

    var explanation: String {
        switch self {
        case .escapesRoot(let path, let root):
            return "\(path) resolves outside \(root)."
        case .isRootItself(let path):
            return "\(path) is a scan root — only its contents may be removed."
        case .criticalSystemPath(let path):
            return "\(path) is in a system or private-data location this app never touches."
        case .protectedLocation(let path):
            return "\(path) is a protected location."
        case .knownFragileCache(let path):
            return "\(path) is a cache macOS does not rebuild cleanly."
        case .symbolicLink(let path):
            return "\(path) is a symbolic link."
        case .volumeRoot(let path):
            return "\(path) is the root of a volume."
        case .crossVolume(let path):
            return "\(path) lives on a different volume than its scan root."
        case .unknownTargetRoot(let root):
            return "\(root) is not a known scan root."
        }
    }
}

/// The single gate every deletion passes through.
///
/// Nothing in this app calls `FileManager.removeItem` or `trashItem` directly —
/// `Cleaner` runs each candidate through `validate(_:against:)` first, and a
/// throw here means the file is left alone. The checks are deliberately
/// redundant: a path has to satisfy all of them, and any one of them can veto.
nonisolated enum PathGuard {

    // MARK: - Reference paths

    private static let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL

    /// Prefixes that are refused unconditionally. No target, and no user choice,
    /// can override these — they are checked before anything else.
    private static let criticalPrefixes: [String] = [
        "/System",
        "/bin",
        "/sbin",
        "/usr",
        "/etc",
        "/dev",
        "/cores",
        "/Network",
        "/private/etc",
        "/private/var/db",
        "/private/var/folders/zz",
        "/Library/Keychains",
        "/Library/Security",
        "/Library/LaunchDaemons",
        "/Library/LaunchAgents",
        home.appendingPathComponent("Library/Keychains").path,
        home.appendingPathComponent("Library/Mobile Documents").path,   // iCloud Drive
        home.appendingPathComponent("Library/Group Containers").path,
        home.appendingPathComponent("Library/Application Support/MobileSync").path, // device backups
        home.appendingPathComponent("Library/LaunchAgents").path,
        home.appendingPathComponent(".ssh").path,
        home.appendingPathComponent(".gnupg").path,
    ]

    /// Directories that may be scanned but never removed themselves.
    /// Their contents can still be candidates; the container cannot.
    private static let protectedDirectories: Set<String> = {
        var paths: Set<String> = [
            "/", "/Applications", "/Library", "/Users", "/Volumes", "/opt", "/private", "/tmp", "/var",
        ]
        let homeChildren = [
            "", "Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies",
            "Music", "Public", "Applications", "Developer",
            "Library/Caches", "Library/Logs", "Library/Containers",
            "Library/Application Support", "Library/Preferences", "Library/HTTPStorages",
            "Library/Developer", "Library/Developer/Xcode", "Library/Developer/CoreSimulator",
        ]
        for child in homeChildren {
            paths.insert(child.isEmpty ? home.path : home.appendingPathComponent(child).path)
        }
        return paths
    }()

    /// Caches that technically regenerate but leave the system in a bad state when
    /// pulled out from under a running daemon. Cheap to keep, expensive to lose.
    private static let fragileCaches: Set<String> = {
        let relative = [
            "Library/Caches/CloudKit",
            "Library/Caches/com.apple.containermanagerd",
            "Library/Caches/com.apple.homed",
            "Library/Caches/com.apple.iCloudHelper",
            "Library/Caches/com.apple.Safari/SafeBrowsing",
            "Library/Caches/FamilyCircle",
        ]
        var paths = Set(relative.map { home.appendingPathComponent($0).path })
        paths.insert("/Library/Caches/com.apple.aned")
        return paths
    }()

    /// Every root the catalog is allowed to operate on. A target whose root is not
    /// in this set is rejected outright, so a malformed catalog entry cannot widen
    /// the blast radius.
    private static let allowedRoots: Set<String> = Set(
        TargetCatalog.all.map { $0.root.standardizedFileURL.path }
    )

    // MARK: - Validation

    /// Confirms `url` may be removed as part of `target`.
    ///
    /// - Returns: the resolved, canonical URL to act on.
    /// - Throws: `GuardViolation` if any check fails. Callers must treat a throw
    ///   as "skip this item", never as "try harder".
    @discardableResult
    static func validate(_ url: URL, against target: CleanupTarget) throws -> URL {
        let root = target.root.standardizedFileURL

        guard allowedRoots.contains(root.path) else {
            throw GuardViolation.unknownTargetRoot(root: root.path)
        }

        // A symlink is refused rather than followed. Resolving one could hand us a
        // path anywhere on disk, and the scanner never offers links as candidates.
        if isSymbolicLink(url) {
            throw GuardViolation.symbolicLink(path: url.path)
        }

        // Canonicalise both sides before comparing. `/tmp` vs `/private/tmp` and
        // `/Users/x/..` style paths must not be able to sneak past the prefix test.
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL

        try assertNotCritical(resolved)

        guard !protectedDirectories.contains(resolved.path) else {
            throw GuardViolation.protectedLocation(path: resolved.path)
        }

        guard !fragileCaches.contains(resolved.path) else {
            throw GuardViolation.knownFragileCache(path: resolved.path)
        }

        guard resolved.path != resolvedRoot.path else {
            throw GuardViolation.isRootItself(path: resolved.path)
        }

        guard isStrictlyContained(resolved, in: resolvedRoot) else {
            throw GuardViolation.escapesRoot(path: resolved.path, root: resolvedRoot.path)
        }

        if isVolumeRoot(resolved) {
            throw GuardViolation.volumeRoot(path: resolved.path)
        }

        guard sameVolume(resolved, resolvedRoot) else {
            throw GuardViolation.crossVolume(path: resolved.path)
        }

        return resolved
    }

    /// Non-throwing form for the scanner, which filters candidates rather than
    /// reporting failures.
    static func isRemovable(_ url: URL, against target: CleanupTarget) -> Bool {
        (try? validate(url, against: target)) != nil
    }

    // MARK: - Individual checks

    private static func assertNotCritical(_ url: URL) throws {
        let path = url.path
        for prefix in criticalPrefixes {
            if path == prefix || path.hasPrefix(prefix + "/") {
                throw GuardViolation.criticalSystemPath(path: path)
            }
        }
    }

    /// Component-wise containment. String prefixes alone would let `/Users/alice-backup`
    /// pass as a child of `/Users/alice`.
    private static func isStrictlyContained(_ url: URL, in root: URL) -> Bool {
        let itemComponents = url.pathComponents
        let rootComponents = root.pathComponents
        guard itemComponents.count > rootComponents.count else { return false }
        return Array(itemComponents.prefix(rootComponents.count)) == rootComponents
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return values?.isSymbolicLink ?? false
    }

    private static func isVolumeRoot(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isVolumeKey, .volumeURLKey]) else {
            return false
        }
        if values.isVolume == true { return true }
        if let volume = values.volume?.standardizedFileURL, volume.path == url.path { return true }
        return false
    }

    private static func sameVolume(_ lhs: URL, _ rhs: URL) -> Bool {
        let lhsID = try? lhs.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        let rhsID = try? rhs.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        // If either side cannot be read we do not block on this check alone; the
        // containment test above already constrains where we are.
        guard let lhsID, let rhsID else { return true }
        return lhsID.isEqual(rhsID)
    }
}

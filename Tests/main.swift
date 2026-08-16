import Foundation

// Read-only checks for the safety layer and the scanner.
//
// Run with Tests/run-tests.sh. Nothing here deletes anything: the scan smoke test
// only measures, and every PathGuard case asserts on the decision, not the effect.
//
// This lives outside the app's synchronized source folder so it is not compiled
// into the app target. It links the same sources the app does, so a careless edit
// to the catalog or the guard fails here.

let home = NSHomeDirectory()
var failures = 0
var checks = 0

func target(_ id: String) -> CleanupTarget {
    guard let match = TargetCatalog.all.first(where: { $0.id == id }) else {
        fatalError("No target with id \(id)")
    }
    return match
}

func expectBlocked(_ path: String, _ targetID: String, _ label: String) {
    checks += 1
    do {
        _ = try PathGuard.validate(URL(fileURLWithPath: path), against: target(targetID))
        print("FAIL  [\(label)] ALLOWED but must be blocked: \(path)")
        failures += 1
    } catch {
        let reason = (error as? GuardViolation)?.explanation ?? "\(error)"
        print("ok    [\(label)] blocked — \(reason)")
    }
}

func expectAllowed(_ path: String, _ targetID: String, _ label: String) {
    checks += 1
    do {
        _ = try PathGuard.validate(URL(fileURLWithPath: path), against: target(targetID))
        print("ok    [\(label)] allowed: \(path)")
    } catch {
        let reason = (error as? GuardViolation)?.explanation ?? "\(error)"
        print("FAIL  [\(label)] BLOCKED but should be allowed: \(path) — \(reason)")
        failures += 1
    }
}

func expect(_ condition: Bool, _ label: String, _ detail: String = "") {
    checks += 1
    if condition {
        print("ok    [\(label)] \(detail)")
    } else {
        print("FAIL  [\(label)] \(detail)")
        failures += 1
    }
}

// MARK: - PathGuard

print("== PathGuard ==")

// Traversal out of the scan root.
expectBlocked("\(home)/Library/Caches/../../Documents", "user.caches", "traversal")
expectBlocked("\(home)/Library/Caches/../../../../etc/passwd", "user.caches", "deep traversal")

// A scan root is never itself a candidate — only its contents.
expectBlocked("\(home)/Library/Caches", "user.caches", "root itself")
expectBlocked("\(home)", "large.files", "home itself")

// Operating system files and credential stores.
expectBlocked("/System/Library/Caches/anything", "system.caches", "system path")
expectBlocked("\(home)/Library/Keychains/login.keychain-db", "user.caches", "keychain")
expectBlocked("\(home)/.ssh/id_rsa", "large.files", "ssh key")
expectBlocked("\(home)/Library/Mobile Documents/big.mov", "large.files", "iCloud Drive")
expectBlocked("\(home)/Library/Group Containers/group.example", "large.files", "group container")

// Top-level user folders may be scanned, never removed.
expectBlocked("\(home)/Documents", "large.files", "Documents folder")
expectBlocked("\(home)/Desktop", "large.files", "Desktop folder")
expectBlocked("/", "large.files", "volume root")

// Caches that do not survive being pulled out from under a running daemon.
expectBlocked("\(home)/Library/Caches/CloudKit", "user.caches", "fragile cache")
expectBlocked("\(home)/Library/Caches/com.apple.containermanagerd", "user.caches", "container manager")

// A path under a different target's root must not validate against this one.
expectBlocked("/Library/Caches/something", "user.caches", "wrong root")

// Ordinary candidates still pass.
expectAllowed("\(home)/Library/Caches/com.example.SomeApp", "user.caches", "ordinary cache")
expectAllowed("\(home)/Documents/huge-video.mov", "large.files", "file inside Documents")
expectAllowed("\(home)/Library/Logs/SomeApp.log", "user.logs", "ordinary log")

// A symlink is refused rather than followed.
let linkDir = URL(fileURLWithPath: "\(home)/Library/Caches/MacCleanerGuardTest")
let link = linkDir.appendingPathComponent("escape")
try? FileManager.default.createDirectory(at: linkDir, withIntermediateDirectories: true)
try? FileManager.default.removeItem(at: link)
try? FileManager.default.createSymbolicLink(
    at: link,
    withDestinationURL: URL(fileURLWithPath: "\(home)/Documents")
)
if FileManager.default.fileExists(atPath: link.path) {
    expectBlocked(link.path, "user.caches", "symlink")
} else {
    print("skip  [symlink] could not create test link")
}
try? FileManager.default.removeItem(at: linkDir)

// MARK: - Catalog

print("\n== Catalog ==")

let ids = TargetCatalog.all.map(\.id)
expect(Set(ids).count == ids.count, "unique ids", "\(ids.count) targets")

expect(
    TargetCatalog.all.allSatisfy { $0.root.path.hasPrefix("/") },
    "roots absolute",
    "every root is tilde-expanded"
)

let permanentTargets = TargetCatalog.all.filter { $0.disposition == .permanent }
expect(
    permanentTargets.count == 1 && permanentTargets.first?.id == "trash",
    "permanent deletion limited to Trash",
    "found: \(permanentTargets.map(\.id))"
)

expect(
    TargetCatalog.all.filter { $0.risk == .safe }.allSatisfy { $0.disposition == .trash },
    "safe targets go to the Trash",
    "no safe target deletes outright"
)

let personalTargets = TargetCatalog.all.filter { $0.group == .personal }
expect(
    personalTargets.allSatisfy { !$0.risk.isSelectedByDefault },
    "personal targets are never pre-selected",
    "\(personalTargets.count) personal targets default to off"
)

let roots = TargetCatalog.all.map(\.root.path)
expect(
    Set(roots).count == roots.count,
    "roots unique",
    "two targets sharing a root would make de-duplication order-dependent"
)

// MARK: - Bundle identifier parsing

print("\n== BundleIDParser ==")

func expectParse(_ input: String, _ expected: String?, _ label: String) {
    checks += 1
    let actual = BundleIDParser.parse(input)
    if actual == expected {
        print("ok    [\(label)] \(input) → \(actual ?? "nil")")
    } else {
        print("FAIL  [\(label)] \(input) → \(actual ?? "nil"), expected \(expected ?? "nil")")
        failures += 1
    }
}

expectParse("com.google.Chrome", "com.google.Chrome", "plain identifier")
expectParse("com.apple.finder.plist", "com.apple.finder", "strips .plist")
expectParse("com.foo.Bar.savedState", "com.foo.Bar", "strips .savedState")
expectParse("com.foo.Bar.binarycookies", "com.foo.Bar", "strips .binarycookies")

// Human-facing folder names must never be treated as identifiers — this is what
// keeps ~/Library/Application Support/Google out of the leftovers list.
expectParse("Google", nil, "bare word")
expectParse("Sublime Text", nil, "name with a space")
expectParse("Backups.backupdb", nil, "two components only")
expectParse("com.foo", nil, "two components only")
expectParse(".GlobalPreferences.plist", nil, "hidden file")

// MARK: - App inventory

print("\n== AppInventory ==")

expect(
    AppInventory.isInstalled(bundleID: "com.apple.finder"),
    "Apple identifiers are never orphaned",
    "com.apple.* is force-installed regardless of LaunchServices"
)
expect(
    !AppInventory.isInstalled(bundleID: "com.maccleaner.definitely-not-real-xyz"),
    "unknown identifier reads as not installed"
)

// MARK: - Scanner smoke test (read-only)

print("\n== Scanner (read-only) ==")

// Every target except the home-wide sweep, which is slow enough to be opt-in.
let runFullSweep = CommandLine.arguments.contains("--full")
let scanIDs = TargetCatalog.all
    .map(\.id)
    .filter { runFullSweep || $0 != "large.files" }

if !runFullSweep {
    print("note  skipping large.files — pass --full to include the home-wide sweep")
}

for id in scanIDs {
    let entry = target(id)
    let result = await DiskScanner.scan(target: entry, largeFileThreshold: 250 * 1024 * 1024)

    if result.missing {
        print("skip  [\(id)] not present on this machine")
        continue
    }

    checks += 1
    let sizesNonNegative = result.items.allSatisfy { $0.size >= 0 }

    let everyRowIsSafe = result.items.allSatisfy { item in
        if item.isContainerSweep {
            // An aggregate row stands for the root itself. It must never validate as
            // removable — cleaning it sweeps the children one level down instead.
            return item.url == entry.root && !PathGuard.isRemovable(item.url, against: entry)
        }
        return PathGuard.isRemovable(item.url, against: entry)
    }

    // Orphan candidates must carry the identifier the engine needs to confirm the
    // owning app is gone; a row without one could never be verified.
    if case .orphanedBundles = entry.expansion {
        checks += 1
        if result.items.allSatisfy({ $0.bundleID != nil }) {
            let unresolved = result.items.filter { !AppInventory.isInstalled(bundleID: $0.bundleID!) }
            print("ok    [\(id)] \(result.items.count) candidates, \(unresolved.count) with no installed app")
        } else {
            print("FAIL  [\(id)] produced an orphan candidate with no bundle identifier")
            failures += 1
        }
    }

    if sizesNonNegative && everyRowIsSafe {
        let total = result.totalSize.formatted(.byteCount(style: .file))
        let sweep = result.items.contains(where: \.isContainerSweep) ? " [aggregate]" : ""
        print("ok    [\(id)] \(result.items.count) items, \(total)\(sweep)\(result.accessDenied ? " (partial — access denied)" : "")")
    } else {
        print("FAIL  [\(id)] produced an unsafe row or a negative size")
        failures += 1
    }
}

// MARK: - Result

print("\n\(checks - failures)/\(checks) checks passed")
if failures > 0 {
    print("FAILED")
    exit(1)
}
print("PASSED")

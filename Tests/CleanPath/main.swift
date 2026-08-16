import Foundation

// DESTRUCTIVE TEST — exercises Cleaner end to end.
//
// Unlike Tests/main.swift, this one really removes files. It only ever touches
// fixtures it creates itself, under uniquely-named directories inside
// ~/Library/Caches, and it verifies afterwards that everything it trashed is
// recoverable at a known path in ~/.Trash.
//
// Run with Tests/run-clean-path-test.sh.

let home = NSHomeDirectory()
let fm = FileManager.default
let caches = URL(fileURLWithPath: "\(home)/Library/Caches")
let trash = URL(fileURLWithPath: "\(home)/.Trash")
let stamp = "\(ProcessInfo.processInfo.processIdentifier)-\(Int(Date().timeIntervalSince1970))"

let targets = Dictionary(uniqueKeysWithValues: TargetCatalog.all.map { ($0.id, $0) })

var checks = 0
var failures = 0
var createdInTrash: [URL] = []

func expect(_ condition: Bool, _ label: String, _ detail: String = "") {
    checks += 1
    if condition {
        print("ok    \(label)\(detail.isEmpty ? "" : " — \(detail)")")
    } else {
        print("FAIL  \(label)\(detail.isEmpty ? "" : " — \(detail)")")
        failures += 1
    }
}

@discardableResult
func makeFile(_ url: URL, bytes: Int) -> URL {
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data(count: bytes).write(to: url)
    return url
}

// Progress callbacks are passed as inline closure literals so they are inferred
// `@Sendable`. A top-level func or variable would be main-actor isolated under this
// project's default isolation and would not convert cleanly.

func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

// MARK: - 1. Single item is trashed, not deleted

print("== 1. Single item → Trash ==")

let singleName = "MCTest-single-\(stamp)"
let singleDir = caches.appendingPathComponent(singleName)
makeFile(singleDir.appendingPathComponent("a.bin"), bytes: 2 * 1024 * 1024)
makeFile(singleDir.appendingPathComponent("nested/b.bin"), bytes: 1024 * 1024)

let singleItem = CleanableItem(
    url: singleDir,
    size: 3 * 1024 * 1024,
    targetID: "user.caches",
    isDirectory: true,
    isSelected: true
)

expect(exists(singleDir), "fixture created", singleDir.lastPathComponent)

let report1 = await Cleaner.clean(items: [singleItem], targets: targets, progress: { _, _, _ in })

expect(report1.removedCount == 1, "removedCount == 1", "got \(report1.removedCount)")
expect(report1.trashedCount == 1, "trashedCount == 1", "got \(report1.trashedCount)")
expect(report1.permanentlyRemovedCount == 0, "nothing removed permanently")
expect(report1.failures.isEmpty, "no failures", "\(report1.failures.map(\.reason))")
expect(!exists(singleDir), "gone from original location")

let singleInTrash = trash.appendingPathComponent(singleName)
expect(exists(singleInTrash), "recoverable in Trash", singleInTrash.path)
if exists(singleInTrash) { createdInTrash.append(singleInTrash) }

// The moved copy must still hold its contents — a "recoverable" file that lost
// its payload would be worse than a clean failure.
let recoveredChild = singleInTrash.appendingPathComponent("a.bin")
let recoveredSize = (try? recoveredChild.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
expect(recoveredSize == 2 * 1024 * 1024, "contents intact after trashing", "\(recoveredSize) bytes")

// MARK: - 2. Container sweep empties the directory but keeps it

print("\n== 2. Container sweep ==")

let sweepName = "MCTest-sweep-\(stamp)"
let sweepDir = caches.appendingPathComponent(sweepName)
let childA = "MCTest-child-a-\(stamp)"
let childB = "MCTest-child-b-\(stamp)"
makeFile(sweepDir.appendingPathComponent("\(childA)/x.bin"), bytes: 512 * 1024)
makeFile(sweepDir.appendingPathComponent("\(childB)/y.bin"), bytes: 512 * 1024)

let sweepItem = CleanableItem(
    url: sweepDir,
    size: 1024 * 1024,
    targetID: "user.caches",
    isDirectory: true,
    isContainerSweep: true,
    isSelected: true
)

let report2 = await Cleaner.clean(items: [sweepItem], targets: targets, progress: { _, _, _ in })

expect(report2.removedCount == 1, "removedCount == 1", "got \(report2.removedCount)")
expect(report2.failures.isEmpty, "no failures", "\(report2.failures.map(\.reason))")
expect(exists(sweepDir), "container directory preserved")

let remaining = (try? fm.contentsOfDirectory(atPath: sweepDir.path))?.count ?? -1
expect(remaining == 0, "container is empty", "\(remaining) entries left")

let childAInTrash = trash.appendingPathComponent(childA)
let childBInTrash = trash.appendingPathComponent(childB)
expect(exists(childAInTrash) && exists(childBInTrash), "both children recoverable in Trash")
if exists(childAInTrash) { createdInTrash.append(childAInTrash) }
if exists(childBInTrash) { createdInTrash.append(childBInTrash) }

try? fm.removeItem(at: sweepDir)

// MARK: - 3. A guard violation removes nothing

print("\n== 3. Guard violation ==")

let escapeItem = CleanableItem(
    url: URL(fileURLWithPath: "\(home)/Library/Caches/../../Documents"),
    name: "Documents",
    size: 0,
    targetID: "user.caches",
    isDirectory: true,
    isSelected: true
)

let report3 = await Cleaner.clean(items: [escapeItem], targets: targets, progress: { _, _, _ in })

expect(report3.removedCount == 0, "nothing removed")
expect(report3.failures.count == 1, "one failure recorded", "got \(report3.failures.count)")
expect(
    report3.failures.first?.kind == .blockedBySafetyCheck,
    "classified as blocked by safety check",
    report3.failures.first?.reason ?? "no reason"
)
expect(exists(URL(fileURLWithPath: "\(home)/Documents")), "~/Documents untouched")

// MARK: - 4. A vanished file is reported, not silently counted

print("\n== 4. Missing file ==")

let missingItem = CleanableItem(
    url: caches.appendingPathComponent("MCTest-missing-\(stamp)"),
    size: 1024,
    targetID: "user.caches",
    isDirectory: false,
    isSelected: true
)

let report4 = await Cleaner.clean(items: [missingItem], targets: targets, progress: { _, _, _ in })

expect(report4.removedCount == 0, "nothing removed")
expect(report4.failures.count == 1, "failure recorded rather than counted as success")
expect(report4.bytesFreed == 0, "no bytes claimed", "got \(report4.bytesFreed)")

// MARK: - 5. Mixed batch — one good, one blocked

print("\n== 5. Mixed batch ==")

let mixedName = "MCTest-mixed-\(stamp)"
let mixedDir = caches.appendingPathComponent(mixedName)
makeFile(mixedDir.appendingPathComponent("z.bin"), bytes: 256 * 1024)

let goodItem = CleanableItem(
    url: mixedDir,
    size: 256 * 1024,
    targetID: "user.caches",
    isDirectory: true,
    isSelected: true
)

let report5 = await Cleaner.clean(
    items: [escapeItem, goodItem],
    targets: targets,
    progress: { _, _, _ in }
)

expect(report5.removedCount == 1, "the valid item still ran", "got \(report5.removedCount)")
expect(report5.failures.count == 1, "the blocked item was reported")
expect(!exists(mixedDir), "valid item removed")
expect(report5.attemptedCount == 2, "every item accounted for", "\(report5.attemptedCount) of 2")

let mixedInTrash = trash.appendingPathComponent(mixedName)
if exists(mixedInTrash) { createdInTrash.append(mixedInTrash) }

// MARK: - 6. Permanent removal, the one target allowed to skip the Trash

print("\n== 6. Permanent removal (Trash target) ==")

let permFile = trash.appendingPathComponent("MCTest-perm-\(stamp).bin")
try? Data(count: 64 * 1024).write(to: permFile)

if exists(permFile) {
    let permItem = CleanableItem(
        url: permFile,
        size: 64 * 1024,
        targetID: "trash",
        isDirectory: false,
        isSelected: true
    )

    let report6 = await Cleaner.clean(items: [permItem], targets: targets, progress: { _, _, _ in })

    expect(report6.permanentlyRemovedCount == 1, "permanentlyRemovedCount == 1", "got \(report6.permanentlyRemovedCount)")
    expect(report6.trashedCount == 0, "not routed through the Trash", "got \(report6.trashedCount)")
    expect(report6.failures.isEmpty, "no failures", "\(report6.failures.map(\.reason))")
    expect(!exists(permFile), "file is gone for good")
} else {
    print("skip  cannot write to ~/.Trash — needs Full Disk Access")
}

// MARK: - Cleanup

print("\n== Cleanup ==")

var leftovers: [String] = []
for url in createdInTrash {
    do {
        try fm.removeItem(at: url)
        print("ok    removed test fixture from Trash: \(url.lastPathComponent)")
    } catch {
        leftovers.append(url.lastPathComponent)
    }
}
if !leftovers.isEmpty {
    print("note  could not remove from Trash (needs Full Disk Access): \(leftovers.joined(separator: ", "))")
}

// MARK: - Result

print("\n\(checks - failures)/\(checks) checks passed")
if failures > 0 {
    print("FAILED")
    exit(1)
}
print("PASSED")

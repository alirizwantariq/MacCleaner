# MacCleaner

A macOS disk cleaner that shows you what it found, explains how risky each item is,
and moves things to the Trash rather than deleting them.

## Safety model

Everything in this app is built around one rule: **the user must be able to undo a
mistake, and the app must never be the one that makes it.**

1. **Nothing is deleted — it is trashed.** `FileManager.trashItem` is used for every
   removal. The single exception is the Trash itself, which is marked
   `.permanent` in the catalog because there is nowhere further to move it, and is
   labelled as such in the UI and the confirmation sheet.

2. **One gate, checked twice.** `PathGuard.validate(_:against:)` is the only route to
   a destructive call. It runs at *clean* time rather than scan time, so a directory
   that changed underneath us is re-checked. It rejects:
   - anything that resolves outside its target's declared root (component-wise, so
     `/Users/alice-backup` is not a child of `/Users/alice`)
   - the scan root itself — only contents are ever removable
   - critical prefixes: `/System`, `/usr`, `/bin`, keychains, `~/.ssh`, iCloud Drive,
     Group Containers, device backups
   - top-level user folders (`~/Documents`, `~/Desktop`, …), which may be *scanned*
     but never removed
   - caches macOS does not rebuild cleanly (`CloudKit`, `containermanagerd`, …)
   - symbolic links, volume roots, and anything on a different volume than its root

3. **Risk drives defaults.** Only `.safe` targets are pre-selected after a scan.
   `.caution` and `.review` — including every Large File and everything in the
   Trash — start deselected. Your own documents are never selected by default.

4. **A confirmation step you can read.** Before anything is removed, a sheet reports
   the total, separates "moving to the Trash" from "removed permanently", and lists
   every non-safe item with its full path.

5. **Failures are reported, never swallowed.** Each item's outcome is recorded. The
   report sheet shows what was skipped and why, and the headline number is measured
   from the volume's free space, not from the sizes the app summed.

6. **Leftovers are found conservatively.** The "uninstalled app" scan only considers
   entries whose *name parses as a bundle identifier* (`com.vendor.App`, three
   components minimum) and only lists them once LaunchServices confirms no installed
   app claims that identifier. A folder called `Google` or `Sublime Text` is never a
   candidate, and `com.apple.*` is force-excluded. All of it is `.review` risk, so
   nothing is pre-selected.

7. **Everything is logged.** Every removal is recorded at notice level via `os.Logger`
   with a readable path, so the audit trail can answer "what did it delete?":

   ```bash
   /usr/bin/log show --predicate 'subsystem == "com.alirizwantariq.MacCleaner"' --last 1h --style compact
   ```

   Use the full path — `log` is also a zsh builtin, which shadows the real tool.

## Architecture

| Path | Role |
| --- | --- |
| `Models/CleanupTarget.swift` | The catalog: 22 locations with risk level, disposition and expansion strategy. Add a location here and the scanner, guard and UI all pick it up. |
| `Models/CleanableItem.swift` | Row and result types. Item identity is the resolved path, so duplicates across overlapping targets collapse. |
| `Core/PathGuard.swift` | The safety gate described above. |
| `Core/AppInventory.swift` | Bundle-identifier parsing, and the LaunchServices check that decides whether an app is still installed. Main-actor, so the scanner collects candidates and the engine filters them. |
| `Core/DiskScanner.swift` | `nonisolated` measurement. Uses allocated size so figures match what the volume gets back. |
| `Core/Cleaner.swift` | The only code that calls destructive `FileManager` APIs. |
| `Core/SystemAccess.swift` | Volume capacity, Full Disk Access probing, Finder hand-offs. |
| `ViewModels/CleanerEngine.swift` | `@MainActor @Observable` orchestrator. Runs scans in a `TaskGroup`, streams results in, supports cancellation. |
| `Views/` | SwiftUI. Grouped disclosure sections, confirmation and report sheets, Settings. |

### Concurrency

The project builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so every
file-system type is explicitly `nonisolated`. Observable state is mutated only on the
main actor; scanning and cleaning run on the global executor via `TaskGroup` and
`Task`. Scan progress counts *completions*, so the bar is monotonic even though
targets finish out of order.

## Requirements and distribution

- macOS 26.5+
- **Full Disk Access** is required to measure and clean system caches and logs.
  Without it the app still runs, warns you in-window, and reports totals as partial.
- The app is **not sandboxed** (`ENABLE_APP_SANDBOX = NO`) — it cannot be, since its
  whole purpose is reaching outside a container. That rules out the Mac App Store;
  distribution means Developer ID signing plus notarization. Hardened runtime is
  already enabled for that.

### App icon

`Icon/AppIcon-1024.png` is the master. Regenerate the ten catalog sizes with:

```bash
python3 Scripts/make-appicon.py Icon/AppIcon-1024.png
```

The master is **full-bleed** — artwork to every edge, no rounded corners or margins of
its own. macOS 26 masks the icon itself, so a pre-shaped master renders nested inside
the system's container with a dark ring around it. (This inverts the pre-Tahoe rule,
where the squircle had to be baked in; `--shape` still produces that older style.)

Note that `actool` writes a legacy `AppIcon.icns` containing only sizes up to 256 px.
That is expected and not a defect: `CFBundleIconName` is set, so macOS resolves the
icon from `Assets.car`, which carries all ten sizes through 1024 px.

### Shipping a build

```bash
TEAM_ID=ABCDE12345 NOTARY_PROFILE=MacCleanerNotary ./Scripts/notarize.sh --dmg
```

Archives, exports with Developer ID, submits to Apple's notary service, staples the
ticket, and verifies with `spctl`. It refuses to start unless both variables are set
and a *Developer ID Application* certificate is in the keychain — all of which need a
paid Apple Developer account ($99/year). Setup instructions are in the script header.

## Tests

There is no Xcode test target — both harnesses link the sources directly and live
outside the synchronized source folder, so they are not compiled into the app.

### Read-only suite (55 checks)

```bash
./Tests/run-tests.sh
```

Asserts the guard's decisions, catalog invariants (only the Trash target may delete
permanently; no two targets share a root), bundle-identifier parsing, and that no scan
produces a row outside its own root. Pass `--full` to include the home-wide Large Files
sweep, which is slow.

### Clean-path suite (28 checks, destructive)

```bash
./Tests/run-clean-path-test.sh
```

Exercises `Cleaner` for real. It creates its own fixtures under uniquely-named
directories in `~/Library/Caches`, then verifies that:

- a removed item is **moved to the Trash**, recoverable at a known path, with its
  contents byte-for-byte intact
- a container sweep empties the directory but **leaves the directory itself**
- a guard violation removes nothing and is reported as `blockedBySafetyCheck`
- a file that vanished between scan and clean is reported, not counted as success,
  and claims no bytes
- in a mixed batch one failure does not abort the rest, and every item is accounted for
- the Trash target — the only `.permanent` one — bypasses the Trash and is reported
  separately

It removes its own fixtures from the Trash afterwards. Writing to `~/.Trash` needs
Full Disk Access; without it that one case is skipped rather than failed.

## Known gaps

- **System locations need admin rights.** `/Library/Caches` and `/Library/Logs`
  entries owned by root will fail to trash. The app reports these as "needs
  administrator access" rather than escalating.

  The real fix is a privileged helper registered with `SMAppService.daemon`, which is
  not implemented for two reasons: it needs a second Xcode target (safer to add
  through Xcode's UI than by hand-editing `project.pbxproj`), and `SMAppService`
  refuses to register a helper that is not signed by the same team as the app — so it
  cannot even be exercised without a Developer ID certificate. It is worth doing once
  the signing setup above is in place.
- **No undo inside the app.** Recovery is via the Finder's Trash.

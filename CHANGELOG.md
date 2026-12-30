# Changelog

All notable changes to this project are documented here.
Full defect analysis lives in [docs/VERIFICATION.md](docs/VERIFICATION.md).

## Verified recovery 1.1.0 (experimental) - Unreleased

- Add opt-in `-RecordUnsupported`. Links, EFS items, files/subdirectories that
  fail with an I/O or access error, and unsupported names inside the source
  are recorded in the pinned manifest instead of stopping the run. They are
  never followed, decrypted or copied. Remaining files are recovered with the
  same SHA-256, no-overwrite guarantees. Any exclusion makes the outcome
  `Partial`, exit 10, in the CLI, receipt and case envelope.
- Resume refuses a mode different from the first run. Default behavior, manifest
  shape and exits 0/20/40 are unchanged when the switch is omitted.
- Add 7 fixture checks: disposable junctions, a file held open without sharing,
  a mocked access-denied subdirectory, a tilde-digit name, limits and CLI/case
  exit 10. No ACL changes, real EFS or physical media.

## Verified recovery 1.0.0 (experimental) - 2026-12-10

- Add a separate readable-file recovery command with an immutable SHA-256 source
  inventory, explicit file-level resume, new-file staging and no-overwrite
  commit. Verify existing and committed copies by content; preserve conflicts
  and interrupted stages. Refuse source mutations, incomplete scans, reparse
  points, EFS, overlap, unsupported namespaces and short aliases.
- Add optional shared case ID/folder integration, structured outcomes, immutable
  logs and a vendored common report contract; preserve legacy Rescue semantics.
- Make legacy path normalization fail closed if an existing short alias remains
  ambiguous after attempted expansion.
- Add 21 safe fixture checks on Windows PowerShell 5.1 and PowerShell 7, including
  interrupted stages, late destination collisions and same-size/time corruption.
  Physical recovery, elevated SelfTest and WinPE build/boot remain unverified.

## [17] - Unreleased

### Changed
- Repair unlocks denied folders one at a time. The recursive permission grant
  now runs last, and only when every folder below the target can be listed and
  none is a junction, symbolic link or mount point. Otherwise it is skipped,
  the reason is listed and Repair returns `1`.
- Repair looks for folder links at every depth before the first change, not
  only within `-Depth`.
- `icacls` calls in Repair and Restore pass `/L`, so a symbolic link is handled
  as the link itself.

- The destructive-switch guard reads the parsed scripts instead of single
  lines, and also covers `Invoke-VerifiedRecovery.ps1` and `recovery/`. Run it
  with `tests/Test-DestructiveSwitches.ps1`.

### Verification limit
- The safe tests use stand-ins for `icacls` and `takeown`. The elevated
  self-test has not been run on this version.

## [16] - 2026-12-10

### Fixed
- Rescue refuses populated destinations, existing files and volume/share roots,
  including during native list-only previews. Hidden entries count as existing
  data. The destination is checked before run artefacts and again before the
  native copy. This intentionally prevents in-place resume.
- Added safe regression cases for destination collisions, hidden files,
  populated directories and volume roots.

### Verification limit
- New checks have not yet been executed on Windows. The version 15 results
  below remain historical. Elevated disposable-fixture testing is required.

## [15] - 2026-12-09

### Fixed
- `-WhatIf` exits before artefacts, ACL probes, prompts or native commands;
  Rescue and Restore now honor `ShouldProcess` for real operations too.
- Restore, Repair and Rescue verification failures return a nonzero status.
  Native stdout, stderr and exit codes are logged; log-open failures prevent
  tool startup, and process resources are disposed.
- Windows argument quoting handles empty arguments, embedded quotes and
  trailing backslashes, including on PowerShell 5.1.
- Scans retain I/O errors and excluded reparse points as incomplete diagnostics.
  Repair refuses incomplete preflight scans; nested recovery compares denied
  path sets rather than stopping when new child denials increase the count.
- Source, destination and backup paths are normalized and checked for overlap
  and existing ancestor links. Previous run artefacts cannot be overwritten.
- Owner records are persisted before changes and distinguish unreadable
  original owners from the owner observed after takeown.
- Snapshot comparisons include attribute changes; Rescue detects additions
  as well as missing paths and owner/ACL changes in the observed scope.

### Added
- A safe regression suite and CI on Windows PowerShell 5.1 and PowerShell 7.
- Explicit documentation of directory scan depth, partial Restore coverage,
  preview behavior and conservative exit statuses.

### Verification limit
- Automated tests use mocked drive tools and disposable files. The historical
  12/12 elevated bench result does not validate this version; rerun SelfTest
  on disposable bench data before using it on client drives.

## [14] - 2026-07-28

Development of this tool happened in one session, driven by testing. Versions
are recorded honestly rather than squashed, because the failures are the most
useful part of the record.

### Verified
- **12/12 self-test checks passing** on Windows 11 / PowerShell 5.1

### Fixed — critical
- **`takeown /R /D Y` removed** (Defect A). Microsoft documents `/D Y` as
  replacing directory permissions with "full control only". On unreadable
  directories — exactly the ones being repaired — it wiped ACLs that the
  pre-flight backup could not have recorded. Unrecoverable data loss.
  Replaced with per-directory `takeown /F <dir> /A`, no `/R`, no `/D`.
- **Scanner reported locked drives as clean** (Defects D and I). Two separate
  causes: `Get-ChildItem -ErrorVariable` not surfacing access errors, then a
  typed `catch` failing to match exceptions PowerShell wraps in
  `MethodInvocationException`. Now probes via `System.IO` with a generic catch
  and full `InnerException` walk.
- **False all-clear from privileged sessions** (Defect J). Accounts with
  `SeBackupPrivilege` enabled bypass DACLs, so a scan reports a client drive
  clean that the customer cannot read. Now probed before every scan, with an
  explicit "this drive is NOT cleared" warning.
- **`/save` and `/restore` paths mismatched** (Defect B). The backup would not
  have restored. Now follows Microsoft's documented `<dir>\*` / `<dir>` pairing.

### Fixed — correctness
- `-Force` now suppresses the `ShouldProcess` prompt too (Defect L). Previously
  an unattended `-Force` run would hang, or silently no-op if answered "No".
- Event-log errors are attributed to the correct disk (Defect M). Previously any
  disk error in the System log was reported against whatever drive was scanned.
- Empty SMART counters no longer read as zero errors — absent data is `unknown`.
- The health verdict can no longer contradict the warnings printed above it.
- `try` as an expression removed (Defect F) — a parse error on PowerShell 5.1,
  which would have disabled every safety check in the file.
- Hashtable splatting for child invocations (Defect K); array splatting passes
  values positionally, so `-Path` was never bound as a parameter name.

### Added
- `-Mode Rescue` — `robocopy /B` copy that reads through broken ACLs without
  modifying the source. The recommended path for client data.
- `-Mode SelfTest` — 12 assertions on a disposable `%TEMP%` fixture, including
  SHA-256 content integrity and proof that the backup genuinely restores.
- `-DryRun` for Repair and Rescue.
- Before/after permission snapshots and `CHANGE-REPORT.txt` on every run.
- Version banner on every run, so a stale copy is immediately obvious.
- Usage summary when run with no arguments.
- Self-test can temporarily drop `SeBackupPrivilege` (own process, reversible)
  so it can run on technician builds.

### Known limitations
- `Restore` re-applies DACLs only; ownership is recorded but not reverted
- Untested: paths over 260 characters, EFS, failing hardware, very large trees
- No software-only method is truly zero-write; use a write blocker for forensics

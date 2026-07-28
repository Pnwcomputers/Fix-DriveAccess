# Changelog

All notable changes to this project are documented here.
Full defect analysis lives in [docs/VERIFICATION.md](docs/VERIFICATION.md).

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

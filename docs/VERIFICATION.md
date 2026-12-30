# Verification record — Fix-DriveAccess.ps1

Originally prepared 2026-07-28; current-version review added 2026-12-09.
Historical records below retain their original context and are not a claim
that version 15 passed the old bench run.

## December 10 coordinated toolkit follow-up

The existing open PR branch was reviewed against main before this follow-up.
The new readable-file recovery path is separate from legacy robocopy Rescue.
See [verified recovery](VERIFIED-RECOVERY.md) for its complete scope and limits.

Local disposable-fixture results for this revision:

- 53/53 safe checks passed on Windows PowerShell 5.1.26100.5514 and
  PowerShell 7.6.9. These supersede the pending v16 safe-suite status below.
- 21/21 new verified-recovery checks passed on both hosts: real fixture file
  copies and SHA-256 comparisons, simulated interruption after staging,
  file-level resume, same-size/time corruption, source mutation, late target
  creation, links/aliases, session lock, inventory bounds and shared case
  success/failure envelopes plus HTML report inclusion.
- 26/26 shared toolkit contract checks passed on both hosts. `git diff --check`
  passed. The new production wrapper/module parse on both hosts.

No ACL modification, drive repair tool, real hardware probe or customer drive
operation was performed. Elevated legacy SelfTest, physical-drive recovery,
ADK image creation, VM/physical WinPE boot, large-tree performance and power-loss
durability remain unverified. These fixture results are not production readiness.

## Version 17 — repair order (pending elevated self-test)

Repair used to start with one recursive `icacls /grant ... /T` on the target.
It now grants on each denied folder by itself, takes ownership only where that
isn't enough, and scans again after each pass. The recursive grant runs last,
after a check of the whole folder tree. The check never follows links. If it
finds a folder link, or a folder it can't list, the recursive grant is skipped
and Repair returns `1`.

The [icacls reference](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/icacls)
says `/L` "Performs the operation on a symbolic link instead of its
destination." All `icacls` calls in Repair and Restore now pass it.

The safe tests check the order and the switches with stand-ins, and the tree
check with a real disposable junction. No `icacls` or `takeown` command was run
for this change. The elevated self-test must pass before this version is used
on a client drive.

## Version 16 — destination safety (pending Windows validation)

Microsoft's [robocopy reference](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/robocopy)
documents the switches required to avoid replacing existing destination files.
Rather than silently skipping potentially incomplete recovered files, Rescue
now requires a fresh or empty dedicated destination and rechecks it immediately
before invoking robocopy. Hidden entries and existing files are rejected; access
errors fail closed. This is not an atomic reservation: concurrent changes after
the final check are not excluded. Keep the destination dedicated to this run.

Four additional safe regression cases were added; they have not been run in
this editing session. The version 15 results below are historical, and the
elevated bench gate remains outstanding.

## Version 15 — historical verification and limits

The safe automated suite in `tests/Run-SafeTests.ps1` parses the production
script, extracts its helper functions, and runs the main flow with every ACL,
hardware, privilege and drive-tool operation replaced by a test double. It
uses ordinary disposable files, a disposable junction and harmless PowerShell
child processes. No real takeown, icacls or robocopy operations are executed.
The workflow runs this gate on Windows PowerShell 5.1 and PowerShell 7.

Regression coverage includes WhatIf with no artefacts/native calls/prompts,
DryRun, Force, nonzero native statuses, incomplete scan diagnostics, nested
recovery progression, metadata/inventory failures, path containment and native
argument round trips. Log-open and missing-executable failures are covered.
The exact current check count is printed by the runner; run it with:

```powershell
.\tests\Run-SafeTests.ps1
```

Local result on 2026-12-09: **48/48 passed on Windows PowerShell
5.1.26100.5514 and 48/48 on PowerShell 7.6.9**, using the original environment.
Both runs include short/long alias containment, real disposable-junction
exclusion, device namespace rejection and visible log-write failure checks.

Behavioral changes were checked against Microsoft's [ShouldProcess guidance](https://learn.microsoft.com/en-us/powershell/scripting/learn/deep-dives/everything-about-shouldprocess),
[Windows argument parsing rules](https://learn.microsoft.com/en-us/cpp/c-language/parsing-c-command-line-arguments)
and [robocopy return codes/options](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/robocopy).
These sources establish command semantics, not end-to-end recovery success.

**Not run for version 15:** the elevated, ACL-changing `-Mode SelfTest` and
real-drive Report/Rescue/Repair/Restore. A fresh 12/12 bench result is required
before client use. The safe suite cannot prove actual NTFS ACL behavior,
privilege handling, hardware health or recovery of unreadable files.

Corrections to earlier broad claims:

- Report tests directory enumeration within the scan depth, not file content
  access. Non-access I/O errors now prevent an all-clear. Reparse points are
  skipped and recorded; Repair refuses discovered scan issues. Deeper links,
  path aliases and concurrent filesystem changes remain a scope limit.
- Before/after snapshots cover observed, depth-limited metadata. Rescue now
  also compares attributes and newly appeared paths. Matching snapshots do
  not prove unchanged file bytes or completeness of inaccessible subtrees.
- `permissions.acl` can omit unreadable entries and excludes the root DACL.
  Restore only replays that file's DACLs; it does not restore owners, the root
  DACL or every unreadable item. A nonempty backup can still be partial.
- Original owners are read before takeown when possible, otherwise explicitly
  marked unknown. After-takeown SDDL is separately staged before granting;
  records are persisted before changes rather than only at successful exit.
- DryRun still creates diagnostics and can run temporary ACL probes. Rescue
  DryRun executes robocopy `/L`. WhatIf is an early action preview, not a scan.
- Native errors make Repair return failure even when directory access later
  recovers. A successful exit is bounded to the operation's stated scope.

---

## STATUS: 12/12 PASS on version 12 — 2026-07-28 15:29

Clean run, no prompts, on Windows 11 / PowerShell 5.1, elevated.

```
PASS  Fixture denies access, and the scanner agrees   armed at level 1; 1 denied path
PASS  Report mode changes no ACLs                     SDDL compared on 3 folders
PASS  DryRun makes no changes                         denied count 1 -> 1
PASS  Rescue reads through the broken ACLs            3/3 files recovered
PASS  Rescue leaves source permissions unchanged
PASS  Rescue writes a before/after change report
PASS  Repair restores access                          0 paths still denied
PASS  Permission backup written and non-empty
PASS  Owner-change manifest written
PASS  All file contents byte-identical after repair   3 files verified by SHA256
PASS  Pre-existing (orphaned) ACE was NOT removed
PASS  Restore re-applies the saved DACLs              access restricted again - backup is real
```

Twelve defects (A–L) were found getting here. Two were found by reading
documentation; **ten were found by running the thing.** Several were critical,
including two separate versions of "the scanner reports a locked drive as
clean" and one destructive `takeown` call that would have wiped client ACLs
irrecoverably.

### Verified

- The scanner finds genuinely denied paths (Defects D and I both fixed)
- Report and DryRun modify nothing
- Rescue reads through a DACL granting the account nothing, recovers every
  file, and leaves source security descriptors byte-identical
- Repair restores access without removing existing ACEs or altering file
  content (SHA-256 verified)
- The permission backup is real: restoring it demonstrably re-imposed the lock
- `-Force` suppresses both confirmation paths (Defect L)

### NOT verified — treat as unknown

- Paths over 260 characters
- EFS-encrypted files
- Drives with bad sectors or failing hardware
- Large trees (the fixture is 3 files, 2 folders)
- Non-NTFS volumes beyond the "no ACLs to repair" notice
- The hardware health gate itself — it has never seen a genuinely failing drive

### Standing operational constraint

The bench machine used for all testing has `SeBackupPrivilege` enabled and
**bypasses DACLs entirely** (Defect J). `-Mode Report` run from that session
will report a client drive clean that the customer cannot read. The script
warns, but the discipline matters more than the warning. Rescue from that
session is fine, and arguably ideal.

---

## 1. Defects found in my own earlier draft

I initially wrote the script using the pattern that appears in most online
guides. Checking it against Microsoft's documentation turned up two defects,
one of which would have destroyed client permissions irrecoverably.

### DEFECT A — `takeown /R /D Y` silently replaces ACLs (CRITICAL)

My first two drafts ran `takeown /F E:\ /R /D Y /A`.

Microsoft's `takeown` reference defines `/d Y` as:

> "**Y** - Take ownership of the directory. **The directory permissions are
> replaced with permission granting the user full control only.**"

So on every directory where the operator lacks List/Read — which is precisely
the set of directories being repaired — the existing ACL is **discarded and
replaced**. An independent write-up reaches the same conclusion: "it replaces
the existing permissions with a new set, not appending as the GUI would have
done… once you run the takeown command, only the Administrators group has any
permissions, even the user loses their rights."

This was worse than a normal destructive operation, because the `icacls /save`
backup taken beforehand **cannot read the ACLs of directories that deny
access**. The permissions destroyed would have been exactly the ones missing
from the backup. Unrecoverable.

**Fix applied.** The script now takes ownership one directory at a time with
`takeown /F "<dir>" /A` — **no `/R`, no `/D`**. The same documentation confirms
`/d` is only usable with `/r` ("You must use this option in conjunction with the
**/r** option"), so without `/r` no ACL replacement path is reachable. Only the
owner field changes.

This works because the owner of a Windows securable object is implicitly granted
`READ_CONTROL` and `WRITE_DAC`. Once we own the directory we can read its ACL,
record it, and then add to it. The script loops (default 8 passes) to walk down
nested locked folders one level at a time.

*Caveat, handled:* an ACE for **OWNER RIGHTS (S-1-3-4)** can revoke that implicit
grant. The script detects and reports these rather than failing mysteriously.

### DEFECT B — `/save` and `/restore` paths were mismatched

My draft ran `icacls "E:\" /save file /T` and restored with `icacls "E:\"
/restore file`. Microsoft's own example pairs them differently:

```
icacls c:\windows\* /save aclfile /t
icacls c:\windows\ /restore aclfile
```

The backup file stores **relative** paths, and `/restore` must be pointed at the
parent of those relative entries. Saving `E:\` rather than `E:\*` would have
produced a backup that did not restore cleanly — a backup that fails at the
moment you need it is worse than none.

**Fix applied.** The script now saves `<Target>\*` and restores `<Target>`,
matching the documented example exactly. Because `\*` does not cover the root
itself, the root's own owner and SDDL are recorded separately in the manifest.

---

## 2. Claims verified as correct

| Claim in the script | Verified against | Result |
|---|---|---|
| `icacls /grant` without `:r` **adds** to existing permissions | icacls reference: "Not adding **:r** means that permissions are added to any previously granted explicit permissions." | ✅ Confirmed |
| `/reset` would replace ACLs with inherited defaults | icacls reference: "Replaces ACLs with default inherited ACLs for all matching files." | ✅ Confirmed — feature removed from the script |
| `/save` and `/restore` handle **DACLs only**, not ownership | icacls reference wording: "Stores **DACLs**…", "Applies stored **DACLs**…" | ✅ Confirmed — script states ownership is not reverted by Restore |
| Numeric SIDs passed to icacls need a `*` prefix | icacls remarks: "If you use a numerical form, affix the wildcard character ***** to the beginning of the SID." | ✅ Confirmed — script auto-prefixes |
| `(OI)(CI)F` is the correct inheritable full-control mask | icacls permission-mask table | ✅ Confirmed |
| `takeown /A` assigns to Administrators, not the current user | takeown reference: "Gives ownership to the Administrators group instead of the current user." | ✅ Confirmed |
| Object owner implicitly holds READ_CONTROL and WRITE_DAC | MS-ADTS / Win32 security docs: "the object's owner is granted the READ_CONTROL and WRITE_DAC rights" unless an OWNER RIGHTS (S-1-3-4) ACE overrides | ✅ Confirmed, with the S-1-3-4 exception handled |
| `robocopy /B` reads through ACLs without modifying the source | robocopy reference: "/b — Copies files in backup mode. In backup mode, robocopy overrides file and folder permission settings (ACLs), which might otherwise block access." Uses SeBackupPrivilege; requires elevation + Administrators/Backup Operators. | ✅ Confirmed |
| robocopy exit codes 0–7 are success, ≥8 is failure | robocopy exit-code table: "Any value equal to or greater than **8** indicates that there was at least one failure." | ✅ Confirmed — script no longer treats `1` as an error |
| `/MIR`, `/PURGE`, `/MOV`, `/MOVE` are the deleting switches | robocopy reference — `/purge` "Deletes destination files…", `/mov` "…deletes them from the source after they're copied." | ✅ Confirmed — **none appear anywhere in the script**; grep-verified |
| robocopy `/L` lists without copying | robocopy reference: "/l — Specifies that files are to be listed only (and not copied, deleted, or time stamped)." | ✅ Confirmed — used for Rescue dry runs |
| `Get-ChildItem -Depth` exists and limits recursion | Get-ChildItem reference: "This parameter was added in PowerShell 5.0 and enables you to control the depth of recursion." | ✅ Confirmed (script requires PS 5.1) |
| SMART may be unavailable through USB bridges | Storage docs + vendor KBs: many enclosures do not pass SMART through | ✅ Confirmed — absence is reported as **unknown**, never as healthy |

---

## 3. Corrections made to secondary defects

| Issue | Why it mattered | Fix |
|---|---|---|
| `ReadToEnd()` on stdout then stderr | If the child fills the stderr pipe while we drain stdout, the process deadlocks. On a large drive `takeown` is chatty enough for this to be real. | stderr is read with `ReadToEndAsync()`; stdout is streamed line-by-line to the log |
| Buffering all of `takeown`'s output in memory | One success line per file; a 500k-file drive is ~50 MB of strings | Streamed to disk, only a progress counter kept in memory |
| Trailing backslash before a closing quote | `"E:\"` is parsed by the command-line parser as `E:"` — a classic Windows quoting bug that would mangle the target path | Trailing backslash runs are doubled before quoting |
| `return $list` unrolled by PowerShell | `.Count` becomes meaningless at 0 or 1 elements, so "0 denied paths" could be misread | `return , $list` |
| Health check treated missing SMART as healthy | Would green-light a repair on a failing drive | Tracks an explicit `Unknown` flag and says so |

---

## 4. Audit of the finished script

Automated checks run against the final file:

| Check | Result |
|---|---|
| Brace / paren / quote balance (custom parser, comment- and string-aware) | ✅ balanced |
| `/MIR`, `/PURGE`, `/MOV`, `/MOVE` present in any executed argument list | ✅ **none** — they appear only inside documentation strings |
| `icacls /reset`, `/remove`, `/deny` anywhere | ✅ **none** |
| `Remove-Item` calls | 2 — both in SelfTest, both fenced to `%TEMP%` by an explicit assertion that aborts cleanup if the path is outside it |
| `takeown /R /D Y` (the destructive form) | 1 — **SelfTest cleanup only**, on a `%TEMP%` folder the function created seconds earlier. Commented in place. Not reachable for a real drive. |
| Dangling variable references after refactor | ✅ none |

### Two more issues caught during this audit

**`/LOG+:` and `/TEE` removed from the robocopy call.** Those switches glue a
path onto the switch token. If the backup folder sits under a username with a
space (`C:\Users\Jon Smith\Desktop\…`), no quoting strategy works cleanly — the
token cannot be quoted as a whole without robocopy misreading it. Since
`Invoke-Native` already streams robocopy's stdout into `run.log`, the switches
were redundant as well as risky. Removed.

**Volume-root copies now exclude `System Volume Information` and
`$RECYCLE.BIN`,** and the script warns about a documented robocopy behaviour:
"If any data is copied from the *root* of a device, the destination directory
adopts the 'hidden' and 'system' attributes during the copy process." Without
that warning a tech could open the destination in Explorer, see nothing, and
conclude the rescue failed.

---

## 5. First real execution — three more defects found

Run on Windows 11 / PowerShell 5.1, elevated, 2026-07-28. **6 of 11 checks
failed.** The failures were all in the script, not the machine.

### DEFECT C — the system-drive guard blocked the self-test itself

The self-test builds its fixture in `%TEMP%`, which lives on `C:`. The
system-drive guard correctly refused, so all four child invocations exited
immediately. No `permissions.acl`, no `owner-changes.csv`, no
`CHANGE-REPORT.txt`, 0/3 files rescued.

**Fix.** Added `-AllowSystemDriveForTesting`, honoured **only** when the
resolved path is also underneath `%TEMP%`. Both conditions are required, so the
switch alone cannot unlock `C:\`, `C:\Users`, or any real data location.

### DEFECT D — the access-denied scanner reported clean on a locked drive (CRITICAL)

`Get-DeniedPaths` returned **0 denied paths** while `Get-FileHash` threw
"Access to the path is denied" on files inside those very folders. It relied on
`Get-ChildItem -ErrorAction SilentlyContinue -ErrorVariable +errs` and then
filtered for `UnauthorizedAccessException`; those error records did not surface
on this build.

This is the most dangerous defect found so far — worse than Defect A, because a
scanner that declares a broken drive clean causes every downstream decision to
be wrong, including "nothing is denied, exiting without any change."

**Fix.** Rewritten to probe each directory directly via
`[System.IO.Directory]::GetDirectories()` / `GetFiles()` inside `try/catch`,
breadth-first with an explicit queue. .NET raises `UnauthorizedAccessException`
deterministically and does not depend on PowerShell's error plumbing. Long
paths and missing directories are handled as distinct cases.

### DEFECT E — the self-test reported PASS for checks that verified nothing

"Report mode changes no ACLs" and "DryRun makes no changes" both reported
**PASS** while the child process was exiting instantly on the guard. A test
that passes because nothing ran is false assurance — precisely the failure mode
this document exists to prevent.

**Fixes.**

- Every child invocation piped to `*> $null`. That is what hid the guard
  message. Child output is now captured to `child-output\<tag>.log` and
  retained, and the harness explicitly detects the guard message.
- Results now have three states: `PASS`, `FAIL`, `SKIP`. If the fixture check
  fails, dependent checks are marked **SKIP — not verified**, never PASS.
- The run exits non-zero if anything is skipped, not only if something fails.
- The fixture check itself is now cross-validated two independent ways: the
  scanner's result *and* a direct `System.IO` probe. If they disagree, that is
  reported as a scanner bug and the run stops.
- `Get-FileHash` failures no longer masquerade as "content changed". An
  unreadable file is recorded as `(UNREADABLE)` and reported as
  "still unreadable after repair".

---

### DEFECT F — `try` used as an expression (would not parse on 5.1)

Four places used:

```powershell
$x = try { (Get-Acl $p).Sddl } catch { '(unreadable)' }
```

Assigning from a `try` statement is a PowerShell 7 feature. On Windows
PowerShell 5.1 it is a **parse error** — and a parse error means the script
never executes at all, including every safety check in it. `if` as an
expression (`$x = if (…) {…} else {…}`) *is* legal on 5.1 and those uses were
left alone.

**Fix.** Replaced with a `Get-SddlOrPlaceholder` helper function, which is
unambiguous on every PowerShell version. The reason is documented in the
function so nobody reintroduces the one-liner.

Also audited for other PS7-only syntax — null-coalescing (`??`), null-conditional
(`?.`), ternary, and pipeline chain operators (`&&`, `||`). None present.

### DEFECT G — WITHDRAWN. My diagnosis was wrong.

I claimed the fixture's `RemoveAccessRule` loop failed to strip inherited ACEs,
leaving Administrators in place. The v6 diagnostics disprove that outright:

```
PATH: ...\LockedFolder
  Owner     : BUILTIN\Administrators
  Protected : True
  ACE count : 1
    S-1-5-21-1111111111-2222222222-3333333333-1001 | FullControl | Allow | inherited=False
  SDDL      : O:BAG:S-1-5-...D:PAI(A;OICI;FA;;;S-1-5-21-1111111111-2222222222-3333333333-1001)
  Directory.GetFiles : OK
```

The DACL is protected, holds exactly one ACE for the ghost SID, and contains
neither Administrators nor the running user. The fixture applied **perfectly**.
`Directory.GetFiles` succeeded anyway.

The underlying claim I cited — that `RemoveAccessRule` cannot remove inherited
ACEs — is itself correct and documented. My error was concluding that it was
the *cause* here. It wasn't: `SetAccessRuleProtection($true, $false)` had
already dropped the inherited entries from the in-memory ACL, so the loop had
nothing left to fail at. I reasoned from a plausible mechanism to a conclusion
without evidence, which is exactly the failure mode this document exists to
catch. The two-step rewrite I shipped in v6 is harmless but was not a fix.

**The actual open question:** an elevated administrator on this machine can
list a directory whose DACL grants that account nothing. The likely
explanations are (a) `SeBackupPrivilege` enabled in the token, which bypasses
DACLs outright, or (b) owner-derived access — the folder's owner is
`BUILTIN\Administrators`, i.e. the caller. I am not asserting which. v7 gathers
the evidence instead of guessing:

- the fixture now **escalates** through three levels and reports which was
  needed — (1) ghost-only DACL, (2) plus ownership handed to the ghost SID,
  (3) plus an explicit Deny for this user and Administrators
- `whoami /priv` output for `SeBackup`/`SeRestore`/`SeTakeOwnership` is dumped
  on failure, with an explicit warning if `SeBackupPrivilege` is Enabled

Level 2 matters most: on a real client drive the owner **is** the dead account,
which is precisely why an administrator gets Access Denied. The original
fixture left the caller as owner, so it may never have modelled the real fault.

### DEFECT I — typed `catch` cannot be trusted on .NET method calls (CRITICAL)

Found while researching the above; this one affects real client drives, not
just the test.

`Get-DeniedPaths` used:

```powershell
try { [System.IO.Directory]::GetDirectories($p) }
catch [System.UnauthorizedAccessException] { ...record as denied... }
catch { continue }
```

When a .NET method invoked from PowerShell throws, PowerShell wraps the
exception in `System.Management.Automation.MethodInvocationException` with the
real exception on `.InnerException`. A typed catch can therefore fail to match,
the error falls through to the generic `catch { continue }`, and **the locked
folder is silently recorded as fine.**

That is the same failure mode as Defect D, reintroduced by the very rewrite
that was meant to fix Defect D. Both the original `Get-ChildItem` version and
my `System.IO` replacement could report a broken drive as clean.

**Fix.** A `Test-IsAccessDenied` helper walks the entire `InnerException`
chain and also checks the HRESULT for `E_ACCESSDENIED` (0x80070005). Every call
site now uses a generic catch plus that helper. No typed catch for access
denial remains anywhere in the script.

### DEFECT J — a scan from a privileged session gives a FALSE ALL-CLEAR (CRITICAL, service-affecting)

Resolved by the v7 escalating fixture on the bench machine. The evidence:

```
SeBackupPrivilege     Back up files and directories     Enabled
SeRestorePrivilege    Restore files and directories     Enabled

PATH: ...\LockedFolder
  Owner     : O:S-1-5-21-1111111111-2222222222-3333333333-1001   (foreign SID)
  Protected : True
    BUILTIN\Administrators   | FullControl | Deny  | inherited=False
    BENCH\User        | FullControl | Deny  | inherited=False
    S-1-5-21-1111111111-...  | FullControl | Allow | inherited=False
  Directory.GetFiles : OK
```

A protected DACL with an explicit **Deny** for both the running user and
`BUILTIN\Administrators`, owned by a SID that does not exist, was **still
fully readable**.

**What is proven:** this account's file access is not governed by DACLs in
this environment.

**What is NOT proven:** the mechanism. Microsoft documents SeBackupPrivilege as
bypassing ACLs only when a handle is opened with `FILE_FLAG_BACKUP_SEMANTICS`,
which `Directory.GetFiles` does not do. SeBackup/SeRestore being *Enabled*
rather than merely present is itself unusual and is characteristic of recovery
and technician builds. The correlation is strong and they are the only
ACL-bypassing privileges enabled, but I am not declaring cause established.

**Why this is the most serious finding so far.** It is not a test problem. Run
`-Mode Report` against a client drive from a session like this and it reports
*"nothing denies access"* — for a drive whose every folder may be inaccessible
to the customer's normal account. A technician could hand back a drive marked
healthy that the customer still cannot read. Nothing in versions 1–7 would have
caught that.

**Fix (v8).** `Test-AclEnforcement` runs before every scan. It builds a throwaway
folder in `%TEMP%` that explicitly denies the current account and tries to read
it. Deliberately mechanism-agnostic — it does not reason about privileges, it
just asks *"can a DACL stop me here?"*. If the answer is no:

- Report mode prints a full-width warning and explicitly states the drive has
  **not** been cleared, instead of the previous "No permission repair needed"
- SelfTest reports `THIS MACHINE CANNOT RUN THE SELF TEST` and exits **2**, a
  distinct code from a genuine failure, stating plainly that this is neither a
  script defect nor a defect in the repair logic
- Both paths point at `-Mode Rescue`, which does not depend on ACLs at all

**Operational consequence for the bench:** this environment is unusable for
diagnosis and *ideal* for rescue. An account that ignores ACLs reads straight
through orphaned SIDs without touching the source drive.

### DEFECT K — array splatting silently broke every child invocation

Found from the `child-output` logs, which is exactly why they were added.
All four children died identically:

```
EXCEPTION: A positional parameter cannot be found that accepts argument
'C:\...\FixDriveAccess_SelfTest_20260728_131819'
```

`Invoke-Child` built its arguments as an **array**:

```powershell
@('-Path', $root, '-Mode', 'Report') + $common
& $PSCommandPath @ScriptArgs
```

Per `about_Splatting`: *"Use an **array** to splat values for **positional
parameters, which do not require parameter names**"*, whereas *"To provide
parameter **name and value pairs**, use the **hash table** syntax."*

So `-Path` was passed as a positional **value** — it bound to `$Path`
(Position 0) as the literal string `"-Path"` — and `$root` then had no
positional slot left. Nothing was ever a parameter name.

This had been broken since `Invoke-Child` was introduced, and it is the reason
earlier runs showed vacuous `PASS` results: the children never ran, so
"Report mode changes no ACLs" passed by doing nothing. Defect E's fix (capture
child output instead of `*> $null`) is what finally made it visible.

**Fix.** All seven call sites converted to hash table splatting. The `param()`
block now declares `[hashtable]$ScriptArgs`, so an array can no longer be
passed by accident, and the reason is documented in place.

### First genuinely meaningful results (v9 run)

With the fixture finally arming (privileges dropped), three checks passed on
real behaviour rather than vacuously:

- **Fixture denies access, and the scanner agrees** — armed at level 1, and
  `Get-DeniedPaths` found the denied path. This validates the Defect D/I fix:
  every prior version reported 0.
- **Rescue leaves source permissions completely unchanged**
- **Pre-existing (orphaned) ACE was NOT removed** — the additive-grant
  property holds; nothing is replaced.

The remaining failures all trace to Defect K, not to the repair logic.

### DEFECT L — `-Force` did not suppress the ShouldProcess prompt

Visible in the v10 run: despite `-Force`, the Repair child stopped and asked

```
Are you sure you want to perform this action?
Performing the operation "Repair access (backup first)" on target "..."
[Y] Yes  [A] Yes to All  [N] No  [L] No to All  [S] Suspend  (default is "Y"):
```

There are **two independent confirmations** in this script and `-Force` only
ever suppressed one of them:

1. the script's own `Read-Host "Type YES to proceed"` — suppressed by `-Force`
2. the confirmation raised by `[CmdletBinding(ConfirmImpact = 'High')]` —
   **not** suppressed. PowerShell prompts whenever `ConfirmImpact` is at or
   above `$ConfirmPreference`, and the default `$ConfirmPreference` is `High`.

Consequences for real use, which are worse than the test failure:

- an unattended `-Force` run would **hang** on a prompt with nobody to answer
- if answered `N` or `L`, `ShouldProcess` returns false, the repair does
  nothing, and the run still looks like it executed

**Fix.** When `-Force` is given and `-Confirm` was not explicitly bound,
`$ConfirmPreference` is set to `None`, so `-Force` means what it documents.
An explicit `-Confirm` still overrides, so the prompt can be forced back on.
The self test deliberately passes only `-Force` (not `-Confirm:$false`) so that
this fix is what gets exercised.

### v10 results — Rescue verified end to end

Seven checks passed on real behaviour:

| Check | Result |
|---|---|
| Fixture denies access, and the scanner agrees | PASS — armed at level 1, 1 denied path |
| Report mode changes no ACLs | PASS — SDDL compared on 3 folders |
| DryRun makes no changes | PASS — denied count 1 → 1 |
| **Rescue reads through the broken ACLs (robocopy /B)** | **PASS — 3/3 files recovered** |
| **Rescue leaves source permissions completely unchanged** | **PASS** |
| Rescue writes a before/after change report | PASS |
| Pre-existing (orphaned) ACE was NOT removed | PASS |

The Rescue path — the one recommended for client data — is now verified
end to end: it reads through a DACL that grants the account nothing, recovers
every file, and leaves the source security descriptors byte-identical.

Repair remains **unverified**; its checks failed only because the operator
answered "No to All" to the prompt Defect L should have suppressed.

### DEFECT G (original text, retained for the record)

The fixture did:

```powershell
$acl.SetAccessRuleProtection($true, $false)
foreach ($r in @($acl.Access)) { [void]$acl.RemoveAccessRule($r) }
```

`RemoveAccessRule` **cannot delete an inherited ACE** — it silently does
nothing. At that point `$acl.Access` still held the inherited entries, so the
Administrators ACE survived and the "locked" folder stayed readable. The test
was arming a blank.

**Fix.** Two steps: persist the protection flag first (which drops the
inherited entries on disk), then re-read the ACL and clear the explicit
entries that actually remain. Folders are now locked deepest-first so the
parent's lock doesn't depend on Bypass-Traverse-Checking to reach the child.

On failure the run now dumps owner, protection flag, every ACE with its
`IsInherited` state, the SDDL, and the result of each `System.IO` probe — so a
fixture problem is diagnosable from one run instead of another guess cycle.

### DEFECT H — fixture failure fell through into the main script

The skip path ended in a bare `return`, which exits the function *before* the
summary block. Result: no results table printed, and control fell through to
the main script, which reported `-Path is required for mode 'SelfTest'`.
Replaced with an `if ($fixtureOk) { … }` guard so the summary and exit code
always run.

### Version stamping added

Every run now prints its version and the resolved script path as the first two
lines. During testing, two consecutive runs produced byte-identical output
because a stale copy was still on disk; there was no way to tell from the
output which build had executed. Now there is.

---

## 6. What I could NOT verify — read this

**The corrected script has not yet been re-run.** The version that was executed
failed; the fixes above are a response to that run and need their own run to
confirm. Do not treat this section as settled until you see 11/11.

Earlier status, retained for honesty: **the script had never been executed.** I have no Windows machine in this
environment; attempts to install PowerShell in the Linux sandbox failed (no
package, no network route to Microsoft's servers). Everything below was
verified statically by me; runtime behaviour comes only from your machine:

- ✅ Brace/paren/quote balance, by parser
- ✅ Every command-line flag against Microsoft's reference documentation
- ✅ Absence of every destructive switch, by grep
- ✅ Logic reviewed by hand
- ❌ **Not** parse-checked by PowerShell itself. I cannot run it here.

The first real run found three defects that static review had not (C, D, E
above). That is the point of the self-test, and it is why the gate below is
11/11 rather than my assurances.

---

## 7. Required procedure before any client drive

**Step 1 — prove the script works on your own bench, on disposable data.**

```powershell
.\Fix-DriveAccess.ps1 -Mode SelfTest
```

This builds a throwaway tree in `%TEMP%`, locks two folders behind a fabricated
dead-machine SID, and asserts:

1. The test fixture genuinely denies access
2. Report mode changes no ACLs (SDDL compared before/after)
3. DryRun changes nothing
4. Rescue recovers all files from the locked folders
5. **Rescue leaves the source SDDL byte-identical**
6. Rescue produces a before/after change report
7. Repair restores access
8. The permission backup exists and is non-empty
9. The owner-change manifest is written
10. **Every file is byte-identical afterwards, verified by SHA-256**
11. The pre-existing orphaned ACE was preserved, not wiped
12. Restore genuinely re-applies the old DACLs

If any check fails, do not proceed.

**Step 2 — read-only assessment of the client drive.**

```powershell
.\Fix-DriveAccess.ps1 -Path E:\
```

**Step 3 — get the data off without touching the drive.**

```powershell
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Rescue -Destination D:\Recovered\Client -DryRun
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Rescue -Destination D:\Recovered\Client
```

For most jobs this is where you stop. The client's data is recovered and their
drive is bit-for-bit as it arrived.

**Step 4 — only if the original drive itself must be fixed in place.**

```powershell
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Repair -DryRun
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Repair
```

Do this **after** step 3 has succeeded, never before.

---

## 8. Residual risk — the honest list

1. **No software method is truly zero-write.** Attaching an NTFS volume to
   Windows permits journal replay, and depending on
   `NtfsDisableLastAccessUpdate`, reads can update last-access timestamps. For a
   forensically pristine requirement, use a hardware write blocker and image the
   drive. This script cannot provide that guarantee and does not claim to.

2. **A failing drive is a different problem.** If SMART is unavailable — common
   on USB — the health gate cannot protect you. If a drive clicks, stalls, or
   throws read errors, stop and image it with `ddrescue`. Permission repair on
   dying hardware risks making things worse.

3. **Ownership is not reverted by Restore.** `icacls /restore` handles DACLs
   only. The manifest records original owners as a forensic record; restoring
   them requires `SeRestorePrivilege` and manual work.

4. **The scan is depth-limited** (default 4). Locked folders deeper than that
   are not seen. Raise `-Depth` if the report looks too clean.

5. **Paths over 260 characters** may be skipped by `icacls` and `takeown`. These
   are counted and listed rather than silently ignored — but they are not fixed.

6. **EFS-encrypted files cannot be opened by any amount of ownership.** They
   need the original user's certificate.

---

## Sources

- [icacls — Microsoft Learn](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/icacls)
- [takeown — Microsoft Learn](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/takeown)
- [robocopy — Microsoft Learn](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/robocopy)
- [Get-ChildItem — Microsoft Learn](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/get-childitem)
- [Get-StorageReliabilityCounter — Microsoft Learn](https://learn.microsoft.com/en-us/powershell/module/storage/get-storagereliabilitycounter)
- [[MS-ADTS]: Blocking Implicit Owner Rights — Microsoft Learn](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-adts/fb7c101d-ec8b-4fbf-bca8-7d7c2d747d0c)
- [Owner of a New Object — Microsoft Learn](https://learn.microsoft.com/en-us/windows/win32/secauthz/owner-of-a-new-object)
- [Beware of takeown and recursively operating — rakhesh.com](https://rakhesh.com/windows/beware-of-takeown-and-recursively-operating/)
- [How to Backup and Restore NTFS Permissions Using iCACLS — Windows OS Hub](https://woshub.com/how-to-backup-and-restore-ntfs-permissions-using-icacls/)
- [Robocopy usage examples — 4sysops](https://4sysops.com/archives/robocopy-usage-examples/)
- [Checking Drive SMART Values in Windows — Plugable KB](https://kb.plugable.com/data-storage/checking-drive-smart-values-in-windows-10)

# Fix-DriveAccess

Restores access to external drives whose files are owned by SIDs from a machine
that no longer exists — the "Access Denied on every folder" job that lands on a
repair bench when a customer's PC dies and their drive gets plugged into
another one.

What's proven and what's next: [ROADMAP.md](ROADMAP.md) and [TODO.md](TODO.md).

Built to be **non-destructive by default, and verifiable before you point it at
a client's drive.**

```powershell
.\Fix-DriveAccess.ps1 -Mode SelfTest       # prove the safeguards work, on a throwaway folder
.\Fix-DriveAccess.ps1 -Path E:\            # read-only assessment
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Rescue -Destination F:\Recovered
```

---

## Why not just run `takeown /R /D Y`?

Because it destroys data you cannot get back.

Almost every guide online recommends:

```
takeown /F E:\ /R /D Y
icacls E:\ /grant Administrators:F /T
```

Microsoft's own [takeown documentation](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/takeown)
defines `/D Y` as:

> "Take ownership of the directory. **The directory permissions are replaced
> with permission granting the user full control only.**"

On every directory where you lack List/Read — precisely the directories you are
trying to repair — the existing ACL is wiped and replaced. And because those
directories were unreadable, an `icacls /save` backup taken beforehand *could
not record them either*. The damage is unrecoverable.

This script takes ownership one directory at a time with `takeown /F "<dir>" /A`
— **no `/R`, no `/D`**. Per the same documentation `/D` is only valid alongside
`/R`, so no ACL-replacement path is reachable. Only the owner field changes.
Once we own a directory we implicitly hold `READ_CONTROL` and `WRITE_DAC`, so
the ACL can then be read, recorded, and *added to* with `icacls /grant`.

---

## Modes

| Mode | Writes to the source? | Use when |
|---|---|---|
| `SelfTest` | No — only `%TEMP%` | Always, before trusting the script |
| `Report` *(default)* | **No** | Read-only assessment |
| `Rescue` | **No** | **Recommended for client data.** Copy it off and stop. |
| `Repair` | **Yes** | Only when the original drive itself must work |
| `Restore` | Yes | Undo a repair's permission changes |

### The recommended path is not to modify the drive at all

`-Mode Rescue` uses `robocopy /B` (backup mode). Microsoft
[documents](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/robocopy)
that in backup mode robocopy *"overrides file and folder permission settings
(ACLs), which might otherwise block access"* — it reads straight through the
dead machine's SIDs without altering a single permission on the source.

For a data-recovery job this is the correct first move: get the data off,
verify it, and only then decide whether the original drive needs fixing.

**Use a new or empty, dedicated destination folder.** Rescue rejects existing files,
subdirectories, volume/share roots and destinations it cannot inspect. This also
applies to `-DryRun`; `-WhatIf` is only an action preview. A failed or interrupted
copy must be retried into a different folder: in-place resume is intentionally
not supported. Keep the partial copy for later comparison. Do not let other
processes write into the recovery destination while the copy runs.

Rescue compares the observed source metadata before and after copying, within
the configured scan depth. This does not verify file contents or unreadable items.

### Experimental SHA-256 verified resume

For **ordinary readable files**, the separate opt-in
[`Invoke-VerifiedRecovery.ps1`](Invoke-VerifiedRecovery.ps1) adds file-level
resume, a pinned SHA-256 inventory, no-overwrite staging/commit, and optional
shared case outcomes. It does not bypass ACLs or decrypt EFS. It requires its
own new/empty destination and cannot resume the existing robocopy Rescue mode.
See [verified recovery scope, examples and limits](docs/VERIFIED-RECOVERY.md).
Each utility remains usable independently. The shared case/report contract is
vendored in `toolkit/`; bulk recovery data can stay on its dedicated volume.

---

## Safety properties

- Report, Repair and Restore do not change file contents. Rescue reads source
  files and writes destination copies; SelfTest uses disposable files.
- No filesystem repair — no `chkdsk`, no `diskpart`, no partition writes
- `icacls /grant` is used **without `:r`**, which the documentation confirms
  *adds* to existing permissions rather than replacing them
- `/reset`, `/remove`, `/deny` and `/setintegritylevel` are never used
- `/MIR`, `/PURGE`, `/MOV`, `/MOVE` — robocopy's deleting switches — appear
  nowhere in the script
- Refuses to run on the system drive
- Readable ACLs are exported before modification; unreadable entries can be
  absent from the backup. Owner changes are logged before each attempt.
- Path, owner, full SDDL and attributes are captured **before and after** any
  procedure, with a `CHANGE-REPORT.txt` diffing them
- File count and byte total compared before/after; a decrease is a failure
- `-WhatIf` previews the action without creating run artefacts, probing ACLs,
  prompting or starting native tools. It does not perform the assessment.
- `-DryRun` writes diagnostics; Repair/Restore print native commands without
  executing them. Rescue runs robocopy `/L` to list the proposed copy.
- Source/output paths are checked for overlap and existing ancestor links.
  Run artefacts must be outside the source and separate from recovered files.
- Existing run artefacts are never overwritten; use a fresh `-BackupDir`.

### Known limits — these are not hypothetical

1. `icacls /save` and `/restore` handle **DACLs only**. Ownership is *not*
   restored by `Restore`. The owner manifest is a record, not a one-click undo.
   The root DACL and entries absent from `permissions.acl` are not restored
   automatically. Restore is a partial undo, even when its command succeeds.
2. An `OWNER RIGHTS` ACE (`S-1-3-4`) can revoke the owner's implicit
   `READ_CONTROL`/`WRITE_DAC`, defeating this approach. Detected and reported.
3. Many USB enclosures do not pass SMART through. Absent data is reported as
   **unknown**, never as healthy.
4. Paths over 260 characters may be skipped by `icacls`/`takeown`. Counted and
   listed rather than silently ignored.
5. **No software-only method is literally zero-write.** Attaching an NTFS
   volume lets Windows replay the journal. For forensic preservation, use a
   hardware write blocker and image the drive.
6. Scans test directory enumeration within `-Depth`, not individual file reads.
   I/O errors are reported as incomplete; junctions and other reparse points
   are excluded. Repair refuses a scan with these issues, and refuses folder
   links at any depth. Denied folders are unlocked one at a time; the recursive
   grant runs last, and only when every folder can be listed and none is a
   link. This is not an isolation boundary for an untrusted tree or protection
   against concurrent path changes.

---

## ⚠ If your session bypasses file permissions

Accounts with `SeBackupPrivilege` **enabled** — common on recovery and
technician builds — can read files regardless of their ACLs. On such a session:

> `-Mode Report` will report a client drive **clean** that the customer cannot
> read.

The script probes for this before every scan and prints a full-width warning,
explicitly stating the drive has *not* been cleared. `SelfTest` detects it too,
and will temporarily drop the privilege (for its own process only, reversibly)
so the test can still run.

**Never clear a drive as healthy from such a session.** Rescue from it is fine —
arguably ideal, since it reads straight through everything.

---

## Verification

This tool ships with [`docs/VERIFICATION.md`](docs/VERIFICATION.md): a record of
every behavioural claim, the Microsoft documentation it was checked against, and
**every defect found during development** — including the ones I got wrong and
had to withdraw.

Fourteen defects were found. Two came from reading documentation; **ten came
from actually running it.** Several were critical, including two separate
versions of *"the scanner reports a locked drive as clean"* and one destructive
`takeown` call.

Historical bench result: **12/12 self-test checks passed** on Windows 11 /
PowerShell 5.1 before version 15. Version 15 adds an automated safe regression
suite; its full elevated bench SelfTest has not been rerun. See the current
record in [`docs/VERIFICATION.md`](docs/VERIFICATION.md).

Run the gate yourself before trusting it:

```powershell
.\Fix-DriveAccess.ps1 -Mode SelfTest
```

It builds a disposable folder in `%TEMP%`, locks it behind a fabricated
dead-machine SID, and asserts twelve properties including SHA-256 file
integrity, that pre-existing ACEs survive, and that the backup genuinely
restores. Anything less than 12/12 means don't use it. **`SKIP` is not `PASS`.**

---

## PNWC WinPE recovery integration (experimental)

The [PNWC WinPE Builder](https://github.com/Pnwcomputers/PNWC-WinPE-Builder)
has a proposed optional Report-mode integration in
[builder PR #3](https://github.com/Pnwcomputers/PNWC-WinPE-Builder/pull/3).
Use the exact reviewed script and independently established SHA-256.
This does not establish WinPE compatibility: the elevated self-test and
a disposable WinPE boot test are required before field use.

Validate the Report mode on a disposable NTFS VHD attached to a VM:
confirm correct source selection, separate report storage, inaccessible
directory handling, incomplete scans and meaningful native/provider failures.
Check the source metadata against an independently acquired baseline.
WinPE privilege behavior and unavailable Storage/WMI providers may differ
from full Windows; unknown health is not a pass. The PE launcher does not
expose Repair, Restore or Rescue. Those modes require their own validation,
including copy content verification and interrupted-copy behavior.
Use a hardware write blocker when forensic preservation is required.

## Requirements

- Windows PowerShell 5.1 or later
- Run **elevated**
- NTFS source volume (other filesystems have no ACLs to repair; Rescue still
  works as a copy tool)
- Repair/Restore require a normal local drive-letter source. Device namespace
  paths are rejected; read-only modes can accept ordinary UNC sources.

```powershell
Unblock-File .\Fix-DriveAccess.ps1
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
```

`-Scope Process` affects only that window and reverts when you close it.

---

## Typical bench workflow

```powershell
# 1. Verify the tool (once per machine, or after any update)
.\Fix-DriveAccess.ps1 -Mode SelfTest

# 2. Read-only look at the drive
.\Fix-DriveAccess.ps1 -Path E:\

# 3. Get the data off without touching the source
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Rescue -Destination F:\Recovered\Client -DryRun
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Rescue -Destination F:\Recovered\Client

# 4. Only if the original drive itself must work — after step 3 succeeded
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Repair -DryRun
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Repair

# Undo a repair
.\Fix-DriveAccess.ps1 -Path E:\ -Mode Restore -RestoreFrom <permissions.acl>
```

For most jobs you stop at step 3. Verify the recovered files separately;
the metadata comparison cannot establish a bit-for-bit source guarantee.

**Stop and image the drive** (`ddrescue`, HDDSuperClone) if it clicks, stalls,
drops out mid-copy, or reports repeated read failures. Permissions are the least
of the problem on a dying disk, and the health gate cannot see SMART through
most USB enclosures.

---

## Artefacts

Each run writes to `<Desktop>\DriveAccessBackups\<label>_<timestamp>\`:

| File | What it is |
|---|---|
| `run.log` | Timestamped diagnostics, native stdout/stderr and exit codes |
| `permissions.acl` | `icacls /save` export — the undo source |
| `permissions-BEFORE.csv` / `-AFTER.csv` | Path, owner, SDDL, attributes |
| `CHANGE-REPORT.txt` | Human-readable diff. **Keep this.** |
| `owner-changes.csv` | Staged owner/SDDL observations, persisted before changes; unknown original owners marked explicitly |

Keep the folder until the customer confirms everything is fine. If they ever
ask what was done to their drive, `CHANGE-REPORT.txt` is the answer.

---

## Contributing

Run the automated regression gate without elevation:

```powershell
.\tests\Run-SafeTests.ps1
```

It runs on Windows PowerShell 5.1 and PowerShell 7 in CI. Main-flow tests mock
all ACL, hardware, privilege and drive-tool operations. Real helper tests use
ordinary temporary files, a disposable junction and a harmless PowerShell
child process. It never launches takeown, icacls or robocopy.

If you change behaviour, `-Mode SelfTest` must still pass 12/12, and the change
belongs in `docs/VERIFICATION.md` with the source you checked it against.

The history of this tool is that plausible reasoning produced confident, wrong
answers repeatedly, and only running it settled anything. Please hold new
changes to that standard.

Exit code `0` means the selected operation completed within its stated scope
(or was previewed/skipped). Exit code `1` means invalid input, an incomplete
scan due to I/O errors, a native-tool error, remaining directory denials or
failed verification. Report warns about excluded reparse points without
assessing their targets; Repair refuses those scan issues.
Repair conservatively returns `1` if any modifying native command failed,
even if later passes restore directory access; inspect `run.log`. Robocopy
codes 0-7 remain nonfatal unless the source metadata check fails. A nonempty
but partial ACL export is warned about rather than treated as a complete undo.

## License

MIT — see [LICENSE](LICENSE).

## Disclaimer

This software is provided without warranty. It is intended for data recovery on
drives you are authorised to work on. **Always have a verified copy of
irreplaceable data before running anything in `Repair` mode** — including this.

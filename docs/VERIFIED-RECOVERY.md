# Experimental verified recovery

`Invoke-VerifiedRecovery.ps1` is an opt-in **ordinary readable-file** recovery
path. The existing `Fix-DriveAccess.ps1 -Mode Rescue` interface and its backup
mode are retained. The two recovery paths use different destination formats;
do not use `-Resume` with an old robocopy destination.

```powershell
# Preview: no enumeration, validation, case files or recovery files.
.\Invoke-VerifiedRecovery.ps1 -Source E:\Users\Client -Destination F:\Recovered\CASE-101 -WhatIf

# Start with a new/empty dedicated folder; record the outcome in a shared case.
.\Invoke-VerifiedRecovery.ps1 -Source E:\Users\Client -Destination F:\Cases\CASE-101\Recovery\readable-files -CaseRoot F:\Cases -CaseId CASE-101

# After interruption, keep the same source, destination and original manifest.
.\Invoke-VerifiedRecovery.ps1 -Source E:\Users\Client -Destination F:\Cases\CASE-101\Recovery\readable-files -CaseRoot F:\Cases -CaseId CASE-101 -Resume
```

Use absolute local paths in their full long spelling. UNC paths, alternate
stream arguments, device paths, reserved Windows names, trailing-dot/space
components, and spellings containing a tilde followed by a digit are refused.
Source/destination overlap, ancestor junctions, symlinks and EFS items fail
closed. `CaseRoot` must be separate from the source tree. Recover into a
dedicated subdirectory strictly below this case's `Recovery` directory or into
a separate destination outside the case parent. Case metadata cannot be inside
the recovery destination. Case details can also refer to bulk data on another
recovery volume.

The new destination contains `.pnwc-recovery/manifest.json`, an immutable
inventory of file paths, lengths and SHA-256 hashes. The module hashes the
complete source before creating the destination. An incomplete scan, read
failure, limit, reparse point or EFS item prevents success. Defaults are at
most 100,000 files, 100,000 directories and 64 directory levels; `-MaxFiles`
also bounds the directory count. Reaching a limit is a failure, not a partial
inventory presented as complete.

Every copy is written with `CreateNew` to a unique stage within the destination
volume, flushed, and checked against the pinned length and SHA-256. The final
two-argument `File.Move` refuses an existing target. The committed file is
hashed again. The module never opens an existing recovered file for writing.
An unrelated file arriving immediately before commit remains intact and causes
failure. Empty directories are included; an unexpected destination entry also
causes failure before copying any files.

Resume requires the original manifest and an unchanged complete source
inventory, including file bytes. It rehashes **every existing recovered file**,
even when size and modification time match. Matching copies are retained;
conflicting copies stop the run and remain untouched. Missing files are copied
from byte zero. Incomplete stages are retained and a new unique stage is used;
resume does not append to partial file bytes. An exclusive session lock excludes
cooperating invocations. Each successful run writes a separate JSON receipt.
Keep manifest, stages and receipt files until the case is reviewed.

`-CaseRoot` and `-CaseId` must be supplied together. The vendored toolkit module
creates common case metadata and appends immutable stage outcomes/log entries.
Recovery success is `Succeeded`/0; a recovery exception is `Failed`/20. The CLI
returns 0 for success, 20 for failure, or 40 when `ShouldProcess` declines the
operation (including `-WhatIf`). Existing Fix-DriveAccess exit codes are unchanged.
Render the case with `Export-PnwcCaseReport` from `toolkit/PNWC.Toolkit.psm1`.
The [central operations manual](https://github.com/Pnwcomputers/PNWC-WinPE-Builder/blob/a410c1f909c858ebe45ba3afafed342d2aaf1aed/docs/OPERATIONS.md)
describes the broader toolkit handoff.

## Record-and-continue mode (`-RecordUnsupported`, 1.1.0)

By default a single link, EFS item or unreadable file stops the whole run before
the destination exists. Real Windows profiles contain legacy junctions such as
`Application Data`, so the default refuses most whole-profile sources. The
opt-in switch keeps every other guarantee and changes only what happens to
these items inside the source tree:

```powershell
.\Invoke-VerifiedRecovery.ps1 -Source E:\Users\Client `
  -Destination F:\Cases\CASE-101\Recovery\profile -CaseRoot F:\Cases -CaseId CASE-101 -RecordUnsupported
```

| Reason recorded | Item | What happens |
| --- | --- | --- |
| `ReparsePoint` | Junction, symlink or other reparse point | Not followed, not created at the destination |
| `Encrypted` | EFS file or directory | Not opened or decrypted; an EFS directory's contents are not inventoried |
| `Unreadable` | File whose open fails with an I/O or access error (for example locked or access denied) | Not copied |
| `UnreadableDirectory` | Subdirectory whose listing fails with an I/O or access error | Created empty; its contents are not claimed |
| `UnsupportedName` | Reserved, trailing dot/space or tilde-digit name | Not copied |

The sorted exclusion list is pinned in `manifest.json` (`Inventory.Excluded`,
`UnsupportedItems: Record`). If anything was recorded, the result is `Partial`,
contract exit **10**, and the CLI exits **10**. A clean source still returns
`Succeeded`/0. The receipt and case envelope carry the count, a per-reason
tally and the first 200 entries. The manifest holds the complete list.

Still failures in this mode: a link or EFS attribute on the source root or its
ancestors, the reserved `.pnwc-recovery` name, missing items, any other error
type, and the `MaxFiles`/`MaxDepth` limits. Exclusions count toward `MaxFiles`.
Resume requires the same setting as the first run. An item that becomes
readable, or stops being readable, changes the pinned inventory, so resume
refuses. Keep that destination and start a new one to recover the remaining
items. The mode does not retry, read around bad sectors, or bypass ACLs.

## Scope and remaining verification

- This copies the unnamed data stream of readable ordinary files only. It does
  not use backup privileges, change ACLs, decrypt EFS, unlock BitLocker, recover
  deleted files, or repair filesystems. Unreadable source data is a failure.
- Named NTFS streams, original security, timestamps, hard-link relationships,
  sparse allocation and other filesystem metadata are outside the content-copy
  contract. Hashes prove the observed bytes match the pinned inventory; they do
  not prove the original data was healthy or every filesystem feature survived.
- Source is read repeatedly: inventory, copying, and a final inventory check.
  There is no VSS snapshot. A changing source makes the run fail; it does not
  silently replace previously recovered data. This is unsuitable for a failing
  or unstable physical drive without a separate recovery plan.
- The lock coordinates this tool only. It does not stop another program or a
  hostile process replacing directories/links after path checks, changing files
  after the last hash, or interfering with state. Keep both trees dedicated and
  quiescent. Windows volume aliases/substituted drives are not identity-checked;
  use independently identified physical source/destination locations.
- An interrupted first manifest write may leave a malformed manifest. Failure
  is conservative: keep that destination and start in a fresh directory. Stages
  are not automatically pruned. Account for their disk usage before retries.
- Fixture tests simulate interruption after staging and a late destination
  collision. They do not establish power-loss durability, very large tree
  performance, ACL bypass, real EFS/BitLocker behavior or physical drive recovery.
  Elevated legacy SelfTest, ADK image build and physical/VM WinPE boot remain
  unverified for this revision. This is not a production-readiness claim.

Run safe checks without elevation:

```powershell
.\tests\Run-SafeTests.ps1
.\tests\Run-VerifiedRecoveryTests.ps1
.\toolkit\Test-PnwcToolkit.ps1
```

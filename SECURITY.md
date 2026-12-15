# Security Policy

Fix-DriveAccess takes ownership of folders, adds ACL entries with `icacls`, reads through permissions with `robocopy /B`, and is meant to be pointed at other people's drives on a repair bench. A flaw can destroy permissions or data that cannot be recovered, or expose files to the wrong account, so please report security and data-safety problems privately.

## Supported versions

There are no tagged releases yet.

| Version | Supported |
| --- | --- |
| `main` branch | Yes |
| Older commits | No. Please re-test on `main` before reporting |
| Forks and modified copies | No |

## How to report

Email **pnwcomputers@pm.me** with the subject `Security: Fix-DriveAccess - <short summary>`.

Please do not open a public issue, discussion or pull request for a vulnerability until it has been fixed.

Fix-DriveAccess is maintained by one person at Pacific Northwest Computers. Reports are read and handled as quickly as possible, but there is no guaranteed response time.

### What to include

- The commit you tested and which script (`Fix-DriveAccess.ps1` or `Invoke-VerifiedRecovery.ps1`)
- The mode and parameters (`SelfTest`, `Report`, `Rescue`, `Repair`, `Restore`, `-DryRun`, `-WhatIf`)
- Windows version, filesystem (NTFS, exFAT, ReFS), and whether the drive was internal, USB or a network share
- Steps to reproduce on a throwaway folder or test volume, ideally starting from `-Mode SelfTest`
- The `CHANGE-REPORT.txt` and log, with usernames, SIDs and paths from real customers removed

Please never send files from a real customer's drive.

## In scope

- Any write to the source drive in a mode documented as read-only (`Report`, `Rescue`, `-DryRun`, `-WhatIf`)
- ACLs being replaced or removed instead of added to, or permissions granted to anyone other than intended
- Following junctions, symlinks or other reparse points outside the target, path traversal, or source/destination overlap checks that can be bypassed
- Overwriting existing files or run artefacts in the destination or backup folder
- `Restore` failing to put back what `Repair` changed when the backup was readable
- `Invoke-VerifiedRecovery.ps1` committing a file whose SHA-256 does not match its inventory
- Logs or reports leaking file contents or secrets

## Out of scope

- The documented limits: unreadable ACLs that cannot be backed up, EFS-encrypted files, and metadata-only comparison in `Rescue`
- Running against the system drive or with arguments the script already refuses
- Bugs in Windows tools (`takeown`, `icacls`, `robocopy`). Please report those to Microsoft.
- Ordinary bugs and feature ideas. Please use [Issues](https://github.com/Pnwcomputers/Fix-DriveAccess/issues) for those.

## Disclosure

Please give a reasonable chance to release a fix before sharing details publicly. Reporters are credited in the changelog unless they prefer not to be.

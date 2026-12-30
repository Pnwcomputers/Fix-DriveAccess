# To-do

The next steps for this project, in order. The bigger picture is in [ROADMAP.md](ROADMAP.md).

**Picking up work (people and AI sessions)**

1. Take the first open item that needs nothing and whose issue has the label `agent-ready`. Only Jon adds that label.
2. Check the item against the current code first. If it's wrong or already done, correct this file instead.
3. One item, one branch, one draft pull request. Put `Closes #<issue>` in it, and move the item to Done here in the same pull request.
4. If an earlier automated pull request is still waiting in this repository, stop. Don't start another.
5. Never merge, release, change secrets or settings, or call something tested that wasn't run. Say what was not tested.
6. Items that need Jon, hardware, Windows, a server, a live deploy or a decision wait for him. Prepare what you can and say so in the issue.

New ideas go in as proposals, at the end, marked "proposal" under From.

In this repository, "needs nothing" means the GitHub Windows runner can prove it. New tests go in `tests/Run-SafeTests.ps1`, and must not change real permissions or run `takeown`, `icacls` or `robocopy`.

## Open

### DRIVE-01: The script recognises an OWNER RIGHTS entry

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** `Test-OwnerRightsAce` looks for the text `S-1-3-4` in the permission string. Microsoft's [SID strings reference](https://learn.microsoft.com/en-us/windows/win32/secauthz/sid-strings) lists the short form `OW` for that account, so the check probably never matches and the README's "detected and reported" isn't true. Not yet confirmed on Windows, so prove it with the test first.
- **Where:** `Fix-DriveAccess.ps1` (`Test-OwnerRightsAce`, line 929), `tests/Run-SafeTests.ps1`
- **Done when:** a new safe test builds a security descriptor in memory with an S-1-3-4 entry and the function returns true, and returns false without one, on both PowerShell versions. If the old code already passes, record that and close the item.
- **Issue:** none yet

### DRIVE-02: A permission probe that fails is reported as "unknown"

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** `Test-AclEnforcement` starts from `Enforced = $true`, and an error only changes the detail text. The report then prints "DACLs are enforced - scan results are meaningful" although the probe never finished.
- **Where:** `Fix-DriveAccess.ps1` (`Test-AclEnforcement`, line 672; the callers at line 1833 and in `Invoke-SelfTest`), `tests/Run-SafeTests.ps1`
- **Done when:** a safe test makes the probe throw, and the report warns that the result is unknown and doesn't print the "enforced" line.
- **Issue:** none yet

### DRIVE-03: The destructive-switch guard catches every way to add one

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The guard step in the Lint workflow matches single lines. Trying its patterns on edited copies of the script, it caught `/MIR` on the first `$roboArgs` line, but missed `/PURGE` on that array's continuation line, `/reset` and `/grant:r` in `$grantArgs`, and `takeown /R /D` on a real folder when `-AlwaysRun` is on the same line.
- **Where:** `.github/workflows/lint.yml` ("Guard against destructive switches"), a small script under `tests/` so it can be run locally
- **Done when:** the guard reads the parsed script instead of single lines, checks `Invoke-VerifiedRecovery.ps1` and `recovery/` too, passes on the current code, and a test shows it fails on each of the four missed cases.
- **Issue:** none yet

### DRIVE-04: The analyzer checks every script that ships

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** PSScriptAnalyzer runs on `Fix-DriveAccess.ps1` only. `Invoke-VerifiedRecovery.ps1`, `recovery/PNWC.VerifiedRecovery.psm1` and `toolkit/PNWC.Toolkit.psm1` are parsed by the tests but never analyzed.
- **Where:** `.github/workflows/lint.yml`. Pinning versions is separate work in [#6](https://github.com/Pnwcomputers/Fix-DriveAccess/issues/6); leave it out.
- **Done when:** the Lint log names all four files as analyzed, and an error-level finding in any of them fails the job. Report findings in `toolkit/` in the issue instead of editing it: that folder is a copy whose original lives in PNWC-WinPE-Builder.
- **Issue:** none yet

### DRIVE-05: Self-test messages match what happened

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The fixture diagnostics print `$probeErr`, which is never set, so they always say "folder is NOT locked", even when the direct probe was denied. Another message says "aborting" when test files are unreadable, but the test carries on. Worth fixing before the bench run in DRIVE-08.
- **Where:** `Fix-DriveAccess.ps1` (`Invoke-SelfTest`, lines 1185 and 1323)
- **Done when:** the diagnostics show the real probe error, and unreadable starting files stop the self-test with a failure. State in the pull request that the elevated self-test itself was not run.
- **Issue:** none yet

### DRIVE-06: Capped scans say they were capped

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The long-path check stops at 50 results and then reports that number as the total. The old-computer account check stops at 500 folders and two levels down, then says "No orphaned SIDs found".
- **Where:** `Fix-DriveAccess.ps1` (`Get-LongPaths`, line 734; `Get-OrphanSidSummary`, line 759; their messages in the report)
- **Done when:** a safe test with more than 50 long paths sees "50 or more" or the true total, and the "none found" message states how many folders were looked at and how deep.
- **Issue:** none yet

### DRIVE-07: The documents match the current script

- **Milestone:** M1
- **Needs:** nothing
- **From:** review of Dec 29
- **Why:** The audit table in `docs/VERIFICATION.md` counts one `takeown /R /D Y` and two `Remove-Item` calls; the script has two and three, all aimed at its own `%TEMP%` folders. The self-test can exit with code 2, which the README doesn't list. The README calls the WinPE builder pull request "proposed", but it was merged on Dec 10, 2026.
- **Where:** `docs/VERIFICATION.md` (section 4), `README.md` (exit codes, WinPE section), the comments at lines 1502 and 1514 of `Fix-DriveAccess.ps1`
- **Done when:** each of those statements matches a search of the script, and the historical test records are left as they were.
- **Issue:** none yet

### DRIVE-08: The elevated self-test is rerun on the current version

- **Milestone:** M2
- **Needs:** Windows, Jon
- **From:** issue #4
- **Why:** The 12 of 12 result is from version 12 of the script, and the script is now at version 17, which changed the order of the Repair steps. The automated tests can't show how real Windows permissions behave.
- **Where:** `docs/VERIFICATION.md`, `README.md`, optional record under `docs/validation-records/`
- **Done when:** the checklist in issue #4 is complete, with Pass, Fail or Skip for each of the 12 checks and the exact commit named.
- **Issue:** #4

### DRIVE-09: The automated checks use fixed tool versions

- **Milestone:** M3
- **Needs:** decision
- **From:** issue #6
- **Why:** The Lint workflow downloads whichever analyzer version is newest that day, so its result can change without a change here. Issue #6 proposes how to pin it; Jon hasn't approved the plan yet.
- **Where:** `.github/workflows/lint.yml`, `.github/dependabot.yml` (new)
- **Done when:** Jon has said yes or no in issue #6 and, if yes, its checklist is complete.
- **Issue:** #6

### DRIVE-10: A first numbered release exists

- **Milestone:** M3
- **Needs:** Jon, decision
- **From:** proposal
- **Why:** There are no tags or releases. The script says version 16 and verified recovery says 1.1.0 "Unreleased", so a technician can't tell which download matches which test result.
- **Where:** `CHANGELOG.md`, `SECURITY.md` (supported versions), GitHub Releases
- **Done when:** DRIVE-08 is done, Jon has picked the version number, and the release notes link both test records.
- **Issue:** none yet

## Done

- DRIVE-00: Roadmap, to-do list and an automatic check of their layout (Dec 29, 2026)

# Roadmap

Fix-DriveAccess is a PowerShell tool for repair technicians that gets a customer's files off, or restores access to, an external drive locked to a computer that no longer exists.

Last checked against the code: Dec 29, 2026. The next steps, in order, are in [TODO.md](TODO.md).

## Where it stands

**Works, with proof:**

- The no-elevation test suites pass on Windows PowerShell 5.1 and PowerShell 7: 53 safe regression checks, 28 verified-recovery checks and 26 toolkit checks on each ([Lint run on `main`, Dec 15, 2026](https://github.com/Pnwcomputers/Fix-DriveAccess/actions/runs/49433712951)). They use stand-ins for the Windows permission tools and ordinary temporary files.
- The full elevated self-test passed 12 of 12 on script version 12, on Windows 11 with PowerShell 5.1, on July 28, 2026 ([docs/VERIFICATION.md](docs/VERIFICATION.md)). That is an older version of the script.

**Not proven yet:**

- The elevated self-test on the current script (version 17). See [#4](https://github.com/Pnwcomputers/Fix-DriveAccess/issues/4).
- Report, Rescue, Repair and Restore on a real drive with the current script.
- Paths over 260 characters, encrypted (EFS) files, failing drives, very large folders, and running from WinPE.

## Milestones

### M1: Reports say only what was checked

A technician can take every "OK" line in a report at face value, because anything the script couldn't check, or stopped counting, is said out loud.

- **Status:** in progress, DRIVE-03 and DRIVE-04 are done
- **Done when:** DRIVE-01 to DRIVE-07 are done and the Lint workflow passes on `main` with the new checks in it.

### M2: The current version is proven on a bench PC

The self-test result in the README belongs to the script people actually download.

- **Status:** not started
- **Done when:** [#4](https://github.com/Pnwcomputers/Fix-DriveAccess/issues/4) is closed with all 12 results recorded for a named commit.

### M3: A first numbered release

A technician can download a fixed version and know which test results belong to it.

- **Status:** not started
- **Done when:** a tagged release exists and its notes link the test run and the bench record for the same commit.

## Later

Ideas with no order yet. Nobody starts these until they move into a milestone.

- Try Report mode in WinPE on a disposable virtual disk (README, "PNWC WinPE recovery integration")
- Bench tests for paths over 260 characters, encrypted files and very large folders (docs/VERIFICATION.md, "NOT verified")
- Put original owners back during Restore; today they are only recorded (README, "Known limits")
- Bench test of verified recovery on a physical drive (docs/VERIFIED-RECOVERY.md, "Scope and remaining verification")

#Requires -Version 5.1
<#
.SYNOPSIS
    Restores access to external drives whose files are owned by SIDs from a
    machine that no longer exists. Non-destructive by design and verifiable
    before you point it at a client drive.

.DESCRIPTION
    ------------------------------------------------------------------------
    WHY THIS SCRIPT DOES NOT USE "takeown /R /D Y"
    ------------------------------------------------------------------------
    Almost every "fix drive permissions" snippet on the internet says to run:

        takeown /F E:\ /R /D Y
        icacls E:\ /grant Administrators:F /T

    The first line is destructive. Microsoft's own documentation for takeown
    states that /D Y means "Take ownership of the directory. THE DIRECTORY
    PERMISSIONS ARE REPLACED WITH PERMISSION GRANTING THE USER FULL CONTROL
    ONLY." On every directory where you lack List/Read, the existing ACL is
    wiped and replaced. Any per-user permissions the client had are gone, and
    because those directories were unreadable, an icacls /save backup taken
    beforehand could not record them either. The damage is unrecoverable.

    This script instead takes ownership one directory at a time, WITHOUT /R
    and WITHOUT /D. Per the same documentation, /D is only valid alongside /R,
    so without /R no ACL replacement happens - only the owner field changes.
    Once we own a directory we implicitly hold READ_CONTROL and WRITE_DAC, so
    we can then read its ACL, back it up, and ADD an ACE with icacls /grant.

    ------------------------------------------------------------------------
    SAFETY PROPERTIES
    ------------------------------------------------------------------------
      * Report/Repair/Restore do not change file contents. Rescue reads the
        source and writes copies to the destination; SelfTest uses fixtures.
      * No filesystem repair. No chkdsk, no diskpart, no partition writes.
      * icacls /grant is used WITHOUT :r, which the documentation confirms
        ADDS to existing explicit permissions rather than replacing them.
      * /reset, /remove, /deny and /setintegritylevel are never used.
      * Refuses to run on the system drive.
      * Readable ACLs are exported before modification. Original owners and
        SDDL are recorded when readable; missing observations stay explicit.
      * File count and byte total are captured before and after. A decrease
        is reported as a failure.
      * -Mode SelfTest builds a disposable folder that reproduces the fault,
        runs the whole repair against it, and proves the safeguards work -
        so you can verify behaviour BEFORE touching client hardware.
      * -DryRun writes diagnostics and previews native changes; Rescue runs
        robocopy /L. -WhatIf exits before probes, logs or native tools.
      * Before and after ANY procedure, the path, owner, full SDDL and
        attributes of every readable item are written to CSV, and a
        CHANGE-REPORT.txt diffs them. Items that became unreadable are
        recorded as "(ACCESS DENIED)" rather than omitted, so a disappearing
        item can never be mistaken for a permission change.

    ------------------------------------------------------------------------
    THE SAFEST OPTION IS NOT TO MODIFY THE DRIVE AT ALL
    ------------------------------------------------------------------------
    -Mode Rescue uses robocopy /B (backup mode). Microsoft's documentation
    states that in backup mode robocopy "overrides file and folder permission
    settings (ACLs), which might otherwise block access" - it reads through
    the dead machine's SIDs using SeBackupPrivilege without altering a single
    permission on the source. For client data recovery this is the correct
    first move: get the data off, verify it, and only then decide whether the
    original drive needs fixing in place.

    Honest caveat: no software-only method is literally zero-write. Simply
    attaching an NTFS volume to Windows lets the OS replay the journal, and
    depending on the NtfsDisableLastAccessUpdate setting, reading files can
    update last-access timestamps. If the drive must be preserved in a
    forensically pristine state, use a hardware write blocker and image it.
    This script does not and cannot provide that guarantee.

    ------------------------------------------------------------------------
    KNOWN LIMITS - read these, they are not hypothetical
    ------------------------------------------------------------------------
      1. icacls /save and /restore handle DACLs only. Ownership is NOT
         restored by /restore. The owner manifest is a record, not a
         one-click undo. Reverting an owner to a SID from a dead machine
         generally requires SeRestorePrivilege and is rarely wanted anyway.
      2. If a directory's ACL contains an OWNER RIGHTS ace (S-1-3-4), the
         owner's implicit READ_CONTROL/WRITE_DAC can be revoked and this
         approach will not work on that directory. The script detects and
         reports this rather than failing silently.
      3. Many USB enclosures do not pass SMART through. Absence of SMART
         data is reported as "unknown", never as "healthy".
      4. Paths over 260 characters may be skipped by icacls/takeown. These
         are reported at the end rather than being silently ignored.

.PARAMETER Path
    Drive root or folder, e.g. "E:\" or "E:\Users\bob".

.PARAMETER Mode
    Report   (default) Read-only assessment. Changes nothing whatsoever.
    Rescue   RECOMMENDED FOR CLIENT DATA. Copies everything off using
             robocopy backup mode, which reads through the broken ACLs
             without altering a single permission on the source drive.
    Repair   Modifies the source drive in place. Backup first, then the
             least invasive fix that works. Only when the client needs the
             original drive itself fixed.
    Restore  Re-apply DACLs from a backup produced by a previous Repair.
    SelfTest Prove the script's safety claims on a disposable folder.

.PARAMETER Destination
    Required for -Mode Rescue. Where the recovered copy is written.

.PARAMETER CopySecurity
    Rescue only. Carries the source ACLs and owner across (/COPYALL).
    OFF by default and that default is deliberate: copying the ACLs would
    faithfully reproduce the dead machine's orphaned SIDs at the
    destination, recreating the exact problem you are trying to solve.
    Leave this off unless you specifically need the original security
    descriptors preserved for evidentiary or audit reasons.

.PARAMETER DryRun
    Repair/Restore print native commands without executing them. Rescue runs
    robocopy /L (list only). Diagnostic logs and temporary probes still run.
    Use -WhatIf for an action preview without probes or run artefacts.

.PARAMETER BackupDir
    Where backups, manifests and the log go.
    Default: <Desktop>\DriveAccessBackups\<label>_<timestamp>

.PARAMETER RestoreFrom
    Required for -Mode Restore. The permissions.acl from a previous Repair.

.PARAMETER GrantTo
    Extra accounts to grant Full Control. BUILTIN\Administrators is always
    included. Raw SIDs are accepted and are automatically given the '*'
    prefix that icacls requires for numeric SIDs.

.PARAMETER Depth
    Directory recursion depth for the read-only scans. Default 4.

.PARAMETER MaxPasses
    How many times to loop the take-ownership/grant cycle when nested
    directories are each individually locked. Default 8.

.PARAMETER SkipHealthCheck
    Bypass the hardware gate. Only if you have already verified the drive.

.PARAMETER Force
    Skip interactive confirmation.

.EXAMPLE
    .\Fix-DriveAccess.ps1 -Mode SelfTest
    Run this FIRST, on your own bench machine. Proves the safeguards work.

.EXAMPLE
    .\Fix-DriveAccess.ps1 -Path E:\
    Read-only report. Cannot change anything.

.EXAMPLE
    .\Fix-DriveAccess.ps1 -Path E:\ -Mode Repair -DryRun
    Shows exactly what would happen. Executes nothing.

.EXAMPLE
    .\Fix-DriveAccess.ps1 -Path E:\ -Mode Repair

.NOTES
    Run elevated. If the drive shows any hardware fault, stop and image it.
    Verified against Microsoft Learn documentation for icacls and takeown,
    2026-07-28. See VERIFICATION.md alongside this script.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Position = 0)]
    [string]$Path,

    [ValidateSet('Report', 'Rescue', 'Repair', 'Restore', 'SelfTest')]
    [string]$Mode = 'Report',

    # Rescue accepts only a new or empty dedicated destination folder.
    [string]$Destination,

    [switch]$CopySecurity,

    [switch]$DryRun,

    [string]$BackupDir,

    [string]$RestoreFrom,

    [string[]]$GrantTo = @(),

    [ValidateRange(1, 30)]
    [int]$Depth = 4,

    [ValidateRange(1, 25)]
    [int]$MaxPasses = 8,

    [switch]$SkipHealthCheck,

    [switch]$Force,

    # Test harness only. Relaxes the system-drive guard, and ONLY for paths
    # underneath %TEMP%. Both conditions must hold. This exists because the
    # self-test fixture necessarily lives in %TEMP%, which is usually on C:.
    # It can never unlock C:\, C:\Users, or any real data location.
    [switch]$AllowSystemDriveForTesting
)

$ErrorActionPreference = 'Stop'
$script:LogFile = $null
$script:DryRun = [bool]$DryRun

# -Force is documented as "skip interactive confirmation", but it only ever
# suppressed this script's own Read-Host prompt. The SEPARATE confirmation
# raised by [CmdletBinding(ConfirmImpact = 'High')] kept firing, because
# PowerShell prompts whenever ConfirmImpact >= $ConfirmPreference and the
# default $ConfirmPreference is 'High'. An unattended -Force run would sit
# waiting on a prompt nobody was there to answer - and if it were answered
# "No to All", the repair would silently do nothing while appearing to run.
# Lowering the preference makes -Force mean what it says. An explicit
# -Confirm still wins, so the caller can always force the prompt back on.
if ($Force -and -not $PSBoundParameters.ContainsKey('Confirm')) {
    $ConfirmPreference = 'None'
}

# Bumped on every functional change. Printed at the start of every run so you
# can always tell which build actually executed. If the banner does not match
# the version you think you are running, you are running a stale copy.
$script:ScriptVersion = '17 (2026-12-29) - repair works folder by folder'

# ============================================================ output helpers =

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'FAIL', 'OK', 'STEP', 'DRY')][string]$Level = 'INFO'
    )
    $line = "[{0}] [{1}] {2}" -f (Get-Date).ToString('HH:mm:ss'), $Level, $Message
    switch ($Level) {
        'FAIL' { Write-Host $line -ForegroundColor Red }
        'WARN' { Write-Host $line -ForegroundColor Yellow }
        'OK'   { Write-Host $line -ForegroundColor Green }
        'STEP' { Write-Host $line -ForegroundColor Cyan }
        'DRY'  { Write-Host $line -ForegroundColor Magenta }
        default { Write-Host $line }
    }
    if ($script:LogFile) {
        try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }
        catch { throw "Cannot write run log '$script:LogFile': $($_.Exception.Message)" }
    }
}

function Write-Banner {
    param([string]$Text, [string]$Color = 'Cyan')
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkGray
    Write-Host "  $Text" -ForegroundColor $Color
    Write-Host ("=" * 74) -ForegroundColor DarkGray
}

function Test-Elevated {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ================================================================ execution ==

function ConvertTo-NativeArgument {
    # Encode raw argv values for Windows PowerShell 5.1, whose .NET Framework
    # ProcessStartInfo lacks ArgumentList. Do not pass pre-quoted fragments.
    param([AllowEmptyString()][string]$Argument)
    if ($Argument.Length -gt 0 -and $Argument -notmatch '[\s"]') { return $Argument }
    $escaped = [regex]::Replace($Argument, '(\\*)"', '$1$1\"')
    $escaped = [regex]::Replace($escaped, '(\\+)$', '$1$1')
    return '"' + $escaped + '"'
}

function Get-NormalizedFileSystemPath {
    param([Parameter(Mandatory)][string]$LiteralPath)
    $pathText = $LiteralPath.Replace('/', '\')
    if ($pathText.StartsWith('\\?\') -or $pathText.StartsWith('\\.\')) {
        throw 'Device namespace paths are unsupported. Use a normal drive-letter or UNC path.'
    }
    $provider = $null; $drive = $null
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath(
        $LiteralPath, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') { throw "A filesystem path is required: $LiteralPath" }
    if ($full.StartsWith('\\?\') -or $full.StartsWith('\\.\')) {
        throw 'Device namespace paths are unsupported. Use a normal drive-letter or UNC path.'
    }
    $full = [System.IO.Path]::GetFullPath($full).TrimEnd('\')
    if ($full -match '^[A-Za-z]:$') { $full += '\' }
    # Expand existing 8.3 aliases before comparing paths. TEMP commonly uses
    # a short user name, and mixed short/long spelling must not hide overlap.
    if ($full -match '~[0-9]') {
        # Get-Item expands an alias in the leaf name, but not its ancestors.
        # Resolve each such component without following away link metadata.
        $expanded = [System.IO.Path]::GetPathRoot($full)
        $components = $full.Substring($expanded.Length).Split('\')
        foreach ($component in $components) {
            $name = $component
            if ($component -match '~[0-9]') {
                try {
                    $name = (Get-Item -LiteralPath ([System.IO.Path]::Combine($expanded, $component)) -Force -ErrorAction Stop).Name
                    if ($name -match '~[0-9]') {
                        throw 'The existing alias did not resolve to an unambiguous long name.'
                    }
                } catch {
                    if ($_.CategoryInfo.Category -ne [System.Management.Automation.ErrorCategory]::ObjectNotFound) {
                        throw "Cannot normalize short path '$LiteralPath': $($_.Exception.Message). Use its full long spelling."
                    }
                }
            }
            $expanded = [System.IO.Path]::Combine($expanded, $name)
        }
        $full = $expanded
    }
    return $full
}

function Test-PathWithin {
    param([string]$Candidate, [string]$Parent)
    $candidateFull = Get-NormalizedFileSystemPath $Candidate
    $parentFull = Get-NormalizedFileSystemPath $Parent
    return $candidateFull.Equals($parentFull, [StringComparison]::OrdinalIgnoreCase) -or
        $candidateFull.StartsWith($parentFull.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Assert-NoReparsePoint {
    # Lexical containment alone cannot protect against links in ancestors.
    param([Parameter(Mandatory)][string]$LiteralPath)
    $current = Get-NormalizedFileSystemPath $LiteralPath
    $filesystemRoot = [System.IO.Path]::GetPathRoot($current).TrimEnd('\')
    while ($current) {
        try {
            $attributes = [System.IO.File]::GetAttributes($current)
            if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "Reparse-point path is not supported: $current. Select its physical location explicitly."
            }
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -isnot [System.IO.FileNotFoundException] -and
                $cause -isnot [System.IO.DirectoryNotFoundException]) { throw }
        }
        if ($current.TrimEnd('\').Equals($filesystemRoot, [StringComparison]::OrdinalIgnoreCase)) { break }
        $current = [System.IO.Path]::GetDirectoryName($current)
    }
}

function Assert-EmptyRescueDestination {
    # Fail closed on unreadable destinations; never mistake denied enumeration
    # for an empty folder. A missing folder is valid.
    param([Parameter(Mandatory)][string]$LiteralPath)
    Assert-NoReparsePoint $LiteralPath
    $root = [System.IO.Path]::GetPathRoot($LiteralPath)
    if ($LiteralPath.TrimEnd('\').Equals($root.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Rescue requires a dedicated recovery folder, not a volume or share root.'
    }
    try {
        $attributes = [System.IO.File]::GetAttributes($LiteralPath)
    } catch {
        $cause = $_.Exception.GetBaseException()
        if ($cause -is [System.IO.FileNotFoundException] -or
            $cause -is [System.IO.DirectoryNotFoundException]) { return }
        throw
    }
    if (($attributes -band [System.IO.FileAttributes]::Directory) -eq 0) {
        throw "Rescue destination is not a directory: $LiteralPath"
    }
    $entries = [System.IO.Directory]::EnumerateFileSystemEntries($LiteralPath).GetEnumerator()
    try {
        if ($entries.MoveNext()) {
            throw "Rescue destination is not empty: $LiteralPath. Select a new recovery folder to preserve existing data."
        }
    } finally {
        $entries.Dispose()
    }
}

function Invoke-Native {
    <#
        Runs a console tool.
          - stdout is streamed to the log so takeown/icacls on a large tree
            cannot balloon memory.
          - stderr is read asynchronously, so a full stderr pipe can never
            deadlock the child while we drain stdout.
          - Honours -DryRun: prints the command and returns 0 without running.
        Returns only the exit code on the pipeline.
    #>
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][AllowEmptyString()][string[]]$Arguments,
        [switch]$Quiet,
        [switch]$AlwaysRun   # used by SelfTest setup, ignores -DryRun
    )

    $argumentLine = ($Arguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' '
    $display = "{0} {1}" -f $Exe, $argumentLine

    if ($script:DryRun -and -not $AlwaysRun) {
        Write-Log "WOULD RUN: $display" 'DRY'
        return 0
    }
    if (-not $Quiet) { Write-Log "> $display" 'INFO' }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = $argumentLine
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    # Open the log before launching a tool that may change permissions.
    $writer = $null
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $lineCount = 0
    $summary = $null
    $started = $false
    try {
        if (-not $script:LogFile) { throw 'No run log has been configured.' }
        $writer = New-Object System.IO.StreamWriter($script:LogFile, $true, (New-Object System.Text.UTF8Encoding($false)))
        $started = $proc.Start()
        if (-not $started) { throw 'The process did not start.' }
        $errTask = $proc.StandardError.ReadToEndAsync()
        while ($null -ne ($line = $proc.StandardOutput.ReadLine())) {
            $writer.WriteLine($line)
            $lineCount++
            if ($line -match 'Successfully processed|Failed processing') { $summary = $line }
            if ($lineCount % 5000 -eq 0) {
                Write-Host ("      ... {0:N0} items" -f $lineCount) -ForegroundColor DarkGray
            }
        }
        $proc.WaitForExit()
        $stderr = $errTask.GetAwaiter().GetResult()
        if ($stderr) { $writer.WriteLine($stderr) }
        $exitCode = $proc.ExitCode
        $writer.Flush()
    } catch {
        # Stop only our own child if logging/streaming fails mid-run.
        if ($started) {
            try { if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() } } catch { }
        }
        throw "Could not run or log '$Exe': $($_.Exception.Message). See run log: $script:LogFile"
    } finally {
        if ($writer) { $writer.Dispose() }
        $proc.Dispose()
    }
    if ($summary -and -not $Quiet) { Write-Log $summary.Trim() 'INFO' }
    Write-Log "$Exe exit code: $exitCode" 'INFO'
    return $exitCode
}

# ================================================================= scanning ==

function Test-IsAccessDenied {
    <#
        Decides whether an ErrorRecord represents an access denial, WITHOUT
        relying on a typed catch.

        Why: when a .NET method called from PowerShell throws, PowerShell
        wraps it in a System.Management.Automation.MethodInvocationException
        with the real exception on .InnerException. A
        `catch [System.UnauthorizedAccessException]` can therefore fail to
        match, the error falls through to a generic catch, and the path is
        silently treated as fine. That is the same class of bug as Defect D:
        a scanner that reports a locked folder as clean.

        This walks the whole InnerException chain and also checks the HRESULT
        for E_ACCESSDENIED (0x80070005), so it is correct regardless of how
        any given PowerShell build wraps things.
    #>
    param($ErrorRecord)

    $e = $ErrorRecord.Exception
    while ($e) {
        if ($e -is [System.UnauthorizedAccessException]) { return $true }
        if ($e -is [System.Security.SecurityException]) { return $true }
        try { if ($e.HResult -eq -2147024891) { return $true } } catch { }   # 0x80070005
        $e = $e.InnerException
    }
    return $false
}

function Get-DeniedPaths {
    <#
        Ground truth for "is this drive actually broken".

        HISTORY - do not revert this to the Get-ChildItem version.
        This originally used:
            Get-ChildItem -Recurse -ErrorAction SilentlyContinue -ErrorVariable +errs
        and then filtered $errs for UnauthorizedAccessException. On a real
        Windows 11 / PowerShell 5.1 box that reported ZERO denied paths while
        Get-FileHash on the very same files threw "Access to the path is
        denied". Whatever the cause - error records not surfacing through
        -ErrorVariable, or a different exception type - the result was a
        scanner that declared a broken drive clean. That is the single most
        dangerous failure mode this script could have, because every
        downstream decision keys off this function.

        It now probes each directory directly through System.IO, which throws
        UnauthorizedAccessException deterministically and does not depend on
        PowerShell's error plumbing. Breadth-first with an explicit queue, so
        one unreadable folder never aborts the walk. Non-access failures and
        intentionally skipped reparse points are retained in ScanIssues;
        zero denied paths alone must not be treated as a complete scan.
    #>
    param([string]$Root, [int]$MaxDepth)

    $denied = New-Object System.Collections.Generic.List[string]
    $script:ScanIssues = New-Object System.Collections.Generic.List[psobject]
    $queue = New-Object System.Collections.Generic.Queue[object]
    $queue.Enqueue([pscustomobject]@{ Path = $Root; Level = 0 })

    function Add-ScanIssue {
        param([string]$ItemPath, [string]$Operation, $ErrorRecord)
        # .NET calls are wrapped by PowerShell. Preserve the actual IO error
        # (including PathTooLongException), rather than the wrapper's type.
        $cause = $ErrorRecord.Exception.GetBaseException()
        $script:ScanIssues.Add([pscustomobject]@{
                Path = $ItemPath; Operation = $Operation; Kind = 'Error'
                ErrorType = $cause.GetType().FullName; Message = $cause.Message
            })
    }

    while ($queue.Count -gt 0) {
        $cur = $queue.Dequeue()
        $p = $cur.Path
        $subDirs = $null

        # Directory.GetDirectories follows junctions and symbolic links. Do
        # not cross the source boundary (or walk a cycle) through one. Check
        # every queued path, including the scan root, before enumerating it.
        try {
            $attrs = [System.IO.File]::GetAttributes($p)
        } catch {
            if (Test-IsAccessDenied $_) {
                if (-not $denied.Contains($p)) { $denied.Add($p) }
            } else { Add-ScanIssue -ItemPath $p -Operation 'GetAttributes' -ErrorRecord $_ }
            continue
        }
        if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $script:ScanIssues.Add([pscustomobject]@{
                    Path = $p; Operation = 'Traverse'; Kind = 'ReparsePoint'
                    ErrorType = ''; Message = 'Reparse point skipped; target was not scanned.'
                })
            continue
        }

        # Can we list this directory's subdirectories?
        # NOTE: generic catch + Test-IsAccessDenied, never a typed catch.
        # See the comment on Test-IsAccessDenied for why a typed catch is
        # unsafe here.
        try {
            $subDirs = [System.IO.Directory]::GetDirectories($p)
        } catch {
            if (Test-IsAccessDenied $_) {
                if (-not $denied.Contains($p)) { $denied.Add($p) }
            } else { Add-ScanIssue -ItemPath $p -Operation 'GetDirectories' -ErrorRecord $_ }
            continue
        }

        # Can we list its files? A folder can allow one and not the other.
        try {
            [void][System.IO.Directory]::GetFiles($p)
        } catch {
            if (Test-IsAccessDenied $_) {
                if (-not $denied.Contains($p)) { $denied.Add($p) }
                continue
            } else { Add-ScanIssue -ItemPath $p -Operation 'GetFiles' -ErrorRecord $_ }
        }

        if ($cur.Level -lt $MaxDepth) {
            foreach ($d in $subDirs) {
                $queue.Enqueue([pscustomobject]@{ Path = $d; Level = $cur.Level + 1 })
            }
        }
    }

    if ($script:ScanIssues.Count -gt 0) {
        Write-Log "Scan incomplete: $($script:ScanIssues.Count) error(s) or skipped reparse point(s)." 'WARN'
        foreach ($issue in ($script:ScanIssues | Select-Object -First 25)) {
            Write-Log "  $($issue.Path) [$($issue.Operation)]: $($issue.Message)" 'WARN'
        }
        if ($script:ScanIssues.Count -gt 25) {
            Write-Log '  Further issues are available in the ScanIssues collection.' 'WARN'
        }
    }

    # Comma stops PowerShell unrolling the list, so .Count is meaningful at 0 and 1.
    return , $denied
}

function Test-OrdinaryFolder {
    # True only when the attributes can be read and the item is not a reparse
    # point. An unreadable item is not assumed to be ordinary.
    param([string]$LiteralPath)
    try {
        $attrs = [System.IO.File]::GetAttributes($LiteralPath)
        return (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -eq 0)
    } catch { return $false }
}

function Get-TreeLinkCheck {
    <#
        Lists every folder below Root at any depth, without following links.
        Links holds the folder reparse points that were found. Unchecked holds
        folders that could not be listed, so their contents are not known.
        The recursive grant runs only when both are empty.
    #>
    param([string]$Root)

    $links = New-Object System.Collections.Generic.List[string]
    $unchecked = New-Object System.Collections.Generic.List[string]
    $queue = New-Object System.Collections.Generic.Queue[string]
    $queue.Enqueue($Root)
    while ($queue.Count -gt 0) {
        $p = $queue.Dequeue()
        try {
            $attrs = [System.IO.File]::GetAttributes($p)
            if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $links.Add($p)
                continue
            }
            foreach ($child in [System.IO.Directory]::GetDirectories($p)) { $queue.Enqueue($child) }
        } catch { $unchecked.Add($p) }
    }
    return [pscustomobject]@{ Links = $links; Unchecked = $unchecked }
}

function Set-TokenPrivilege {
    <#
        Enables or DISABLES a privilege in this process's own access token.

        Used by the self test only, to temporarily drop SeBackupPrivilege on
        machines where it is enabled - otherwise no ACL can deny this account
        and the test cannot arm itself.

        Safety, verified against the AdjustTokenPrivileges documentation:
          * "The AdjustTokenPrivileges function cannot add new privileges to
            the access token. It can only enable or disable the token's
            existing privileges." So this can never escalate anything; the
            only direction available to us is downward.
          * Attributes = None means "the function disables the privilege".
            We never pass SE_PRIVILEGE_REMOVED, which the docs describe as
            irreversible.
          * The change affects this process only and dies with it.
    #>
    param(
        [Parameter(Mandatory)][string]$Privilege,
        [bool]$Enable
    )

    if (-not ('FixDriveAccess.TokenPriv' -as [type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace FixDriveAccess {
    public static class TokenPriv {
        [StructLayout(LayoutKind.Sequential)]
        public struct LUID { public uint LowPart; public int HighPart; }
        [StructLayout(LayoutKind.Sequential)]
        public struct LUID_AND_ATTRIBUTES { public LUID Luid; public uint Attributes; }
        [StructLayout(LayoutKind.Sequential)]
        public struct TOKEN_PRIVILEGES { public uint PrivilegeCount; public LUID_AND_ATTRIBUTES Privileges; }

        [DllImport("advapi32.dll", SetLastError = true)]
        static extern bool OpenProcessToken(IntPtr h, uint acc, out IntPtr tok);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool LookupPrivilegeValue(string sys, string name, out LUID luid);
        [DllImport("advapi32.dll", SetLastError = true)]
        static extern bool AdjustTokenPrivileges(IntPtr tok, bool disableAll,
            ref TOKEN_PRIVILEGES newState, uint len, IntPtr prev, IntPtr retLen);
        [DllImport("kernel32.dll")]
        static extern IntPtr GetCurrentProcess();
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool CloseHandle(IntPtr h);

        const uint TOKEN_ADJUST_PRIVILEGES = 0x0020;
        const uint TOKEN_QUERY = 0x0008;
        const uint SE_PRIVILEGE_ENABLED = 0x0002;

        public static bool Set(string privilege, bool enable) {
            IntPtr tok = IntPtr.Zero;
            if (!OpenProcessToken(GetCurrentProcess(),
                    TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, out tok)) return false;
            try {
                LUID luid;
                if (!LookupPrivilegeValue(null, privilege, out luid)) return false;
                TOKEN_PRIVILEGES tp = new TOKEN_PRIVILEGES();
                tp.PrivilegeCount = 1;
                tp.Privileges.Luid = luid;
                // SE_PRIVILEGE_ENABLED to enable; 0 ("None") to disable.
                tp.Privileges.Attributes = enable ? SE_PRIVILEGE_ENABLED : 0;
                if (!AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero))
                    return false;
                // ERROR_NOT_ALL_ASSIGNED (1300) means the token lacks it.
                return Marshal.GetLastWin32Error() == 0;
            } finally {
                if (tok != IntPtr.Zero) CloseHandle(tok);
            }
        }
    }
}
'@
    }

    try { return [FixDriveAccess.TokenPriv]::Set($Privilege, $Enable) }
    catch { return $false }
}

function Test-AclEnforcement {
    <#
        Determines EMPIRICALLY whether this account's file access is actually
        governed by DACLs, by building a folder that explicitly denies this
        account and then trying to read it.

        Why this exists
        ---------------
        On a bench machine observed 2026-07-28 (SeBackupPrivilege and
        SeRestorePrivilege Enabled in the token), a folder with a protected
        DACL, an explicit Deny for both the running user and
        BUILTIN\Administrators, and ownership assigned to a foreign SID was
        STILL fully readable. On such a machine this script's scan will report
        "nothing denies access" for a client drive that is genuinely full of
        orphaned SIDs - a false all-clear that could see a drive handed back
        which the customer still cannot read.

        This probe is mechanism-agnostic on purpose. It does not try to reason
        about which privilege is responsible; it just asks "can a DACL stop me
        here, yes or no", which is the only thing the caller needs to know.
    #>
    $probe = Join-Path $env:TEMP ("FixDriveAccess_AclProbe_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $out = [pscustomobject]@{ Enforced = $true; Detail = 'DACLs are enforced for this account' }

    try {
        New-Item -ItemType Directory -Path $probe -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $probe 'probe.txt') -Value 'probe' -Force

        $acl = Get-Acl -LiteralPath $probe
        $acl.SetAccessRuleProtection($true, $false)
        Set-Acl -LiteralPath $probe -AclObject $acl

        $acl = Get-Acl -LiteralPath $probe
        foreach ($r in @($acl.Access)) { [void]$acl.RemoveAccessRule($r) }
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
        foreach ($who in @($me, $admins)) {
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
                        $who, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Deny')))
        }
        Set-Acl -LiteralPath $probe -AclObject $acl

        $blocked = $false
        try { [void][System.IO.Directory]::GetFiles($probe) }
        catch { $blocked = (Test-IsAccessDenied $_) }

        $out.Enforced = $blocked
        if (-not $blocked) {
            $out.Detail = 'a folder explicitly denying this account was still readable'
        }
    } catch {
        $out.Detail = "probe inconclusive: $($_.Exception.Message)"
    } finally {
        try {
            Invoke-Native -Exe 'takeown.exe' -Arguments @('/F', $probe, '/R', '/D', 'Y', '/A') -Quiet -AlwaysRun | Out-Null
            Invoke-Native -Exe 'icacls.exe' -Arguments @($probe, '/grant', 'BUILTIN\Administrators:(OI)(CI)F', '/T', '/C', '/Q') -Quiet -AlwaysRun | Out-Null
            Remove-Item -LiteralPath $probe -Recurse -Force -ErrorAction SilentlyContinue
        } catch { }
    }
    return $out
}

function Get-LongPaths {
    param([string]$Root, [int]$MaxDepth)
    $long = New-Object System.Collections.Generic.List[string]
    Get-ChildItem -LiteralPath $Root -Recurse -Depth $MaxDepth -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName.Length -ge 250 } |
        Select-Object -First 50 |
        ForEach-Object { $long.Add($_.FullName) }
    return , $long
}

function Get-Inventory {
    <#
        Cheap integrity yardstick. Counted before and after the repair.
        The count may legitimately GO UP as locked folders become readable.
        It must never go DOWN - that would mean something was destroyed.
    #>
    param([string]$Root, [int]$MaxDepth)
    $files = 0; $bytes = [int64]0; $dirs = 0
    Get-ChildItem -LiteralPath $Root -Recurse -Depth $MaxDepth -Force -ErrorAction SilentlyContinue |
        ForEach-Object {
            if ($_.PSIsContainer) { $dirs++ } else { $files++; $bytes += $_.Length }
        }
    [pscustomobject]@{ Files = $files; Dirs = $dirs; Bytes = $bytes }
}

function Get-OrphanSidSummary {
    param([string]$Root, [int]$MaxDepth)
    $sids = @{}
    $items = New-Object System.Collections.Generic.List[string]
    $items.Add($Root)
    Get-ChildItem -LiteralPath $Root -Directory -Recurse -Depth ([Math]::Min($MaxDepth, 2)) -Force `
        -ErrorAction SilentlyContinue | Select-Object -First 500 |
        ForEach-Object { $items.Add($_.FullName) }

    foreach ($i in $items) {
        try { $acl = Get-Acl -LiteralPath $i -ErrorAction Stop } catch { continue }
        try {
            if ($acl.Owner -match '^S-1-5-21-') {
                if (-not $sids.ContainsKey($acl.Owner)) { $sids[$acl.Owner] = 0 }
                $sids[$acl.Owner]++
            }
        } catch { }
        foreach ($ace in $acl.Access) {
            $v = $ace.IdentityReference.Value
            if ($v -match '^S-1-5-21-') {
                if (-not $sids.ContainsKey($v)) { $sids[$v] = 0 }
                $sids[$v]++
            }
        }
    }
    return $sids
}

function Save-PermissionSnapshot {
    <#
        Records path / owner / full SDDL / attributes for every item the
        current token can read, to a CSV. Taken before and after any
        procedure so the two can be diffed line by line.

        Items we cannot read are recorded with Sddl='(ACCESS DENIED)' rather
        than being silently omitted - an omission would look like a deletion
        in the diff.
    #>
    param([string]$Root, [int]$MaxDepth, [string]$OutFile, [string]$Stage)

    $rows = New-Object System.Collections.Generic.List[psobject]

    function Add-Row {
        param($ItemPath, $IsDir)
        $owner = ''; $sddl = ''; $attrs = ''
        try {
            $a = Get-Acl -LiteralPath $ItemPath -ErrorAction Stop
            $owner = $a.Owner; $sddl = $a.Sddl
        } catch {
            # Generic catch + unwrap, for consistency with the scanner. Get-Acl
            # is a cmdlet so its errors are not wrapped, but relying on that
            # distinction per-call site is how the scanner bug happened.
            if (Test-IsAccessDenied $_) { $sddl = '(ACCESS DENIED)' }
            else { $sddl = "(ERROR: $($_.Exception.GetType().Name))" }
        }
        try { $attrs = [string](Get-Item -LiteralPath $ItemPath -Force -ErrorAction Stop).Attributes } catch { }

        $rows.Add([pscustomobject]@{
                Stage = $Stage; Path = $ItemPath; Type = $(if ($IsDir) { 'Dir' } else { 'File' })
                Owner = $owner; Attributes = $attrs; Sddl = $sddl
            })
    }

    Add-Row -ItemPath $Root -IsDir $true
    Get-ChildItem -LiteralPath $Root -Recurse -Depth $MaxDepth -Force -ErrorAction SilentlyContinue |
        ForEach-Object { Add-Row -ItemPath $_.FullName -IsDir $_.PSIsContainer }

    $rows | Export-Csv -LiteralPath $OutFile -NoTypeInformation -Encoding UTF8
    Write-Log ("Snapshot '{0}': {1:N0} items -> {2}" -f $Stage, $rows.Count, (Split-Path $OutFile -Leaf)) 'OK'
    return $rows.Count
}

function Compare-PermissionSnapshots {
    <#
        Diffs two snapshot CSVs and writes a human-readable change report.
        This is the artefact to keep on file for the client: it states
        exactly which permissions and owners changed, and confirms that
        nothing vanished.
    #>
    param([string]$BeforeCsv, [string]$AfterCsv, [string]$OutFile)

    $before = @{}
    Import-Csv -LiteralPath $BeforeCsv | ForEach-Object { $before[$_.Path] = $_ }
    $after = @{}
    Import-Csv -LiteralPath $AfterCsv | ForEach-Object { $after[$_.Path] = $_ }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Permission change report")
    $lines.Add("Generated : $(Get-Date)")
    $lines.Add("Before    : $BeforeCsv")
    $lines.Add("After     : $AfterCsv")
    $lines.Add("")

    $vanished = @($before.Keys | Where-Object { -not $after.ContainsKey($_) })
    $appeared = @($after.Keys | Where-Object { -not $before.ContainsKey($_) })
    $ownerChanged = New-Object System.Collections.Generic.List[string]
    $sddlChanged = New-Object System.Collections.Generic.List[string]
    $attributesChanged = New-Object System.Collections.Generic.List[string]

    foreach ($p in $before.Keys) {
        if (-not $after.ContainsKey($p)) { continue }
        if ($before[$p].Owner -ne $after[$p].Owner) {
            $ownerChanged.Add("  $p`r`n      was: $($before[$p].Owner)`r`n      now: $($after[$p].Owner)")
        }
        if ($before[$p].Sddl -ne $after[$p].Sddl) {
            $sddlChanged.Add("  $p`r`n      was: $($before[$p].Sddl)`r`n      now: $($after[$p].Sddl)")
        }
        if ($before[$p].Attributes -ne $after[$p].Attributes) {
            $attributesChanged.Add("  $p`r`n      was: $($before[$p].Attributes)`r`n      now: $($after[$p].Attributes)")
        }
    }

    $lines.Add("SUMMARY")
    $lines.Add("  Items present before      : $($before.Count)")
    $lines.Add("  Items present after       : $($after.Count)")
    $lines.Add("  Items that DISAPPEARED    : $($vanished.Count)   <-- must be 0")
    $lines.Add("  Items newly visible       : $($appeared.Count)   (expected: unlocked folders)")
    $lines.Add("  Owner changed             : $($ownerChanged.Count)")
    $lines.Add("  Permissions (SDDL) changed: $($sddlChanged.Count)")
    $lines.Add("  Attributes changed        : $($attributesChanged.Count)")
    $lines.Add("")

    if ($vanished.Count -gt 0) {
        $lines.Add("!!! ITEMS THAT DISAPPEARED - INVESTIGATE IMMEDIATELY !!!")
        $vanished | ForEach-Object { $lines.Add("  $_") }
        $lines.Add("")
    }
    if ($ownerChanged.Count -gt 0) {
        $lines.Add("OWNER CHANGES"); $ownerChanged | ForEach-Object { $lines.Add($_) }; $lines.Add("")
    }
    if ($sddlChanged.Count -gt 0) {
        $lines.Add("PERMISSION CHANGES"); $sddlChanged | ForEach-Object { $lines.Add($_) }; $lines.Add("")
    }
    if ($attributesChanged.Count -gt 0) {
        $lines.Add("ATTRIBUTE CHANGES"); $attributesChanged | ForEach-Object { $lines.Add($_) }; $lines.Add("")
    }
    if ($appeared.Count -gt 0) {
        $lines.Add("NEWLY VISIBLE ITEMS (first 200)")
        $appeared | Select-Object -First 200 | ForEach-Object { $lines.Add("  $_") }
    }

    $lines | Out-File -LiteralPath $OutFile -Encoding UTF8
    Write-Log "Change report: $OutFile" 'OK'

    return [pscustomobject]@{
        Vanished = $vanished.Count; Appeared = $appeared.Count
        OwnerChanged = $ownerChanged.Count; SddlChanged = $sddlChanged.Count
        AttributesChanged = $attributesChanged.Count
    }
}

function Get-SddlOrPlaceholder {
    <#
        Returns an item's SDDL, or a placeholder if it cannot be read.

        This exists because the obvious one-liner
            $x = try { (Get-Acl $p).Sddl } catch { '(unreadable)' }
        assigns from a try statement. That is valid in PowerShell 7 but is a
        PARSE ERROR in Windows PowerShell 5.1 - and a parse error kills the
        whole script before any line executes, including every safety check.
        A plain function is unambiguous on every version.
    #>
    param([string]$ItemPath, [string]$Placeholder = '(unreadable)')
    try {
        return (Get-Acl -LiteralPath $ItemPath -ErrorAction Stop).Sddl
    } catch {
        return $Placeholder
    }
}

function Test-OwnerRightsAce {
    # S-1-3-4 (OWNER RIGHTS) can strip the owner's implicit READ_CONTROL and
    # WRITE_DAC. Where present, taking ownership will not let us fix the DACL.
    param([string]$ItemPath)
    try {
        $acl = Get-Acl -LiteralPath $ItemPath -ErrorAction Stop
        $descriptor = [System.Security.AccessControl.RawSecurityDescriptor]::new($acl.GetSecurityDescriptorBinaryForm(), 0)
        foreach ($ace in $descriptor.DiscretionaryAcl) {
            if ($ace -is [System.Security.AccessControl.KnownAce] -and $ace.SecurityIdentifier.Value -eq 'S-1-3-4') {
                return $true
            }
        }
        return $false
    } catch { return $false }
}

# ============================================================ health check ===

function Test-DriveHealth {
    param([string]$Letter)

    $v = [pscustomobject]@{ Safe = $true; Unknown = $false; Concern = $false; Reasons = @() }
    if (-not $Letter) { return $v }

    try {
        $vol = Get-Volume -DriveLetter $Letter -ErrorAction Stop
        Write-Log ("Volume      : {0}  FS={1}  {2:N1} GB total / {3:N1} GB free  Health={4}" -f `
            $(if ($vol.FileSystemLabel) { $vol.FileSystemLabel } else { '(no label)' }), `
                $vol.FileSystem, ($vol.Size / 1GB), ($vol.SizeRemaining / 1GB), $vol.HealthStatus) 'INFO'
        if ($vol.HealthStatus -ne 'Healthy') {
            $v.Safe = $false; $v.Reasons += "Volume health is '$($vol.HealthStatus)'."
        }
        if ($vol.FileSystem -ne 'NTFS') {
            $v.Reasons += "Filesystem is $($vol.FileSystem), not NTFS - there are no ACLs to repair."
        }
    } catch { Write-Log "Could not read volume info." 'WARN'; $v.Unknown = $true }

    try {
        $part = Get-Partition -DriveLetter $Letter -ErrorAction Stop
        $disk = Get-Disk -Number $part.DiskNumber -ErrorAction Stop
        Write-Log ("Disk        : {0}  Bus={1}  OpStatus={2}  Health={3}" -f `
                $disk.FriendlyName, $disk.BusType, $disk.OperationalStatus, $disk.HealthStatus) 'INFO'
        if ($disk.HealthStatus -and $disk.HealthStatus -ne 'Healthy') {
            $v.Safe = $false; $v.Reasons += "Physical disk health is '$($disk.HealthStatus)'."
        }

        $pd = Get-PhysicalDisk -ErrorAction SilentlyContinue |
            Where-Object { $_.DeviceId -eq [string]$part.DiskNumber } | Select-Object -First 1
        if ($pd) {
            $rc = $pd | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
            if ($rc) {
                # The cmdlet can return an object whose counters are all NULL -
                # observed on a USB flash drive, which printed
                #   "ReadErrUncorrected= WriteErrUncorrected= Temp=0"
                # A null compared with -gt 0 is false, so empty counters were
                # being read as "zero errors" and reported as verified healthy.
                # Absent data is UNKNOWN, never OK.
                $haveCounters = ($null -ne $rc.ReadErrorsUncorrected) -or
                                ($null -ne $rc.WriteErrorsUncorrected)

                Write-Log ("Reliability : ReadErrUncorrected={0} WriteErrUncorrected={1} Temp={2}" -f `
                    $(if ($null -ne $rc.ReadErrorsUncorrected) { $rc.ReadErrorsUncorrected } else { '(none reported)' }), `
                    $(if ($null -ne $rc.WriteErrorsUncorrected) { $rc.WriteErrorsUncorrected } else { '(none reported)' }), `
                    $(if ($rc.Temperature) { $rc.Temperature } else { '(none reported)' })) 'INFO'

                if (-not $haveCounters) {
                    $v.Unknown = $true
                    Write-Log "Reliability counters came back empty. This is NOT a clean bill" 'WARN'
                    Write-Log "of health - the drive simply did not report anything." 'WARN'
                } elseif (($rc.ReadErrorsUncorrected -gt 0) -or ($rc.WriteErrorsUncorrected -gt 0)) {
                    $v.Safe = $false; $v.Reasons += "Disk reports uncorrected read/write errors."
                }
            } else {
                $v.Unknown = $true
                Write-Log "SMART/reliability data not exposed. Many USB bridges do not pass it" 'WARN'
                Write-Log "through, so this is NOT evidence the drive is healthy - only unknown." 'WARN'
            }
        }
    } catch {
        $v.Unknown = $true
        Write-Log "Could not query the physical disk (normal for many USB enclosures)." 'WARN'
    }

    # Event-log check.
    #
    # This USED to report every disk error in the System log against whatever
    # drive was being scanned. Observed 2026-07-28: the same
    #   "controller error on \Device\Harddisk4\DR4"
    # was reported for two different USB drives, because neither was
    # necessarily Harddisk4. Attributing an unrelated disk's fault to the
    # customer's drive is its own kind of false information, and repeated
    # false alarms train an operator to ignore the warning that matters.
    #
    # Events are now split: those naming THIS disk are attributed to it and
    # raise a concern; everything else is reported separately as being about
    # another device.
    try {
        $diskNum = $null
        try { $diskNum = (Get-Partition -DriveLetter $Letter -ErrorAction Stop).DiskNumber } catch { }

        $ev = Get-WinEvent -FilterHashtable @{
            LogName = 'System'; ProviderName = 'Microsoft-Windows-Ntfs', 'disk', 'volmgr'
            Level = 1, 2; StartTime = (Get-Date).AddDays(-7)
        } -ErrorAction SilentlyContinue | Select-Object -First 40

        if ($ev) {
            $mine = @()
            $other = @()
            foreach ($e in $ev) {
                $msg = [string]$e.Message
                $isMine = $false
                if ($null -ne $diskNum) {
                    # "\Device\Harddisk4\DR4" or "\Device\HarddiskVolume4"
                    if ($msg -match "Harddisk$diskNum\b" -or $msg -match "\\Device\\Harddisk$diskNum\\") { $isMine = $true }
                }
                if ($msg -match "\b$([regex]::Escape($Letter)):" ) { $isMine = $true }
                if ($isMine) { $mine += $e } else { $other += $e }
            }

            if ($mine.Count -gt 0) {
                $v.Concern = $true
                $v.Reasons += "$($mine.Count) event-log error(s) naming THIS disk in the last 7 days."
                Write-Log "Event-log errors naming this disk:" 'WARN'
                $mine | Select-Object -First 5 | ForEach-Object {
                    Write-Log ("    {0}  {1}" -f $_.TimeCreated, (($_.Message -split "`n")[0]).Trim()) 'WARN'
                }
            }

            if ($other.Count -gt 0) {
                Write-Log "$($other.Count) disk error(s) in the log refer to OTHER devices - not counted" 'INFO'
                Write-Log "against this drive. Shown for context only:" 'INFO'
                $other | Select-Object -First 3 | ForEach-Object {
                    Write-Log ("    {0}  {1}" -f $_.TimeCreated, (($_.Message -split "`n")[0]).Trim()) 'INFO'
                }
                if ($null -eq $diskNum) {
                    Write-Log "(Disk number for $Letter`: could not be determined, so none of these" 'INFO'
                    Write-Log " could be matched to it either way.)" 'INFO'
                }
            }
        }
    } catch { }

    return $v
}

# ================================================================= SELFTEST ==

function Invoke-SelfTest {
    Write-Banner "SELF TEST - proving the safeguards on a disposable folder" 'Magenta'
    Write-Log "Script version : $script:ScriptVersion" 'STEP'
    Write-Log "Running from   : $PSCommandPath" 'STEP'

    $root   = Join-Path $env:TEMP ("FixDriveAccess_SelfTest_" + [guid]::NewGuid().ToString('N'))
    $locked = Join-Path $root 'LockedFolder'
    $nested = Join-Path $locked 'Nested'
    $open   = Join-Path $root 'OpenFolder'

    # Child-process output goes here, NOT to $null. An earlier version piped
    # every sub-invocation to $null, which hid the fact that all four of them
    # were exiting immediately on the system-drive guard. The self test then
    # reported PASS for checks that had verified nothing at all.
    $childLogs = Join-Path $BackupDir 'child-output'
    New-Item -ItemType Directory -Path $childLogs -Force | Out-Null

    $results = New-Object System.Collections.Generic.List[psobject]

    function Add-Result {
        param($Name, $Pass, $Detail, [switch]$Skip)
        $status = if ($Skip) { 'SKIP' } elseif ($Pass) { 'PASS' } else { 'FAIL' }
        $results.Add([pscustomobject]@{ Test = $Name; Status = $status; Detail = $Detail })
        switch ($status) {
            'PASS' { Write-Log "PASS  $Name" 'OK' }
            'SKIP' { Write-Log "SKIP  $Name - $Detail" 'WARN' }
            default { Write-Log "FAIL  $Name - $Detail" 'FAIL' }
        }
    }

    function Invoke-Child {
        # Runs this script as a child process, capturing every stream to a
        # file so failures are visible instead of silently swallowed.
        # ScriptArgs MUST be a hashtable, not an array. Per about_Splatting:
        # "Use an array to splat values for positional parameters, which do
        # not require parameter names" - an array splat passes '-Path' as a
        # positional VALUE, not as a parameter name. That is what killed every
        # child invocation until v10, with
        #   "A positional parameter cannot be found that accepts argument ..."
        # Hash table splatting is the only form that binds by name.
        param([string]$Tag, [hashtable]$ScriptArgs)
        $log = Join-Path $childLogs "$Tag.log"
        try {
            & $PSCommandPath @ScriptArgs *>&1 | Out-File -LiteralPath $log -Encoding UTF8
        } catch {
            "EXCEPTION: $($_.Exception.Message)" | Out-File -LiteralPath $log -Encoding UTF8 -Append
        }
        $text = if (Test-Path $log) { Get-Content -LiteralPath $log -Raw } else { '' }
        if ($text -match 'Refusing to operate on the system drive') {
            Write-Log "Child '$Tag' was blocked by the system-drive guard - see $log" 'FAIL'
        }
        return $text
    }

    function Get-SafeHashes {
        # Never let an unreadable file turn into a false "content changed"
        # verdict. Unreadable is recorded as its own state.
        param([string]$Base)
        $out = @{}
        Get-ChildItem -LiteralPath $Base -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notlike (Join-Path $Base '_*') } |
            ForEach-Object {
                $rel = $_.FullName.Substring($Base.Length)
                $h = $null
                try { $h = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256 -ErrorAction Stop).Hash }
                catch { $h = '(UNREADABLE)' }
                $out[$rel] = $h
            }
        return $out
    }

    $fixtureOk = $false

    # ----------------------------------------------------------------------
    # If this account bypasses DACLs, the test cannot arm itself. Rather than
    # give up, try dropping the privileges responsible - for this process
    # only, reversibly - so the test can run here after all.
    # ----------------------------------------------------------------------
    $privDropped = @()
    $enf = Test-AclEnforcement
    if ($enf.Enforced) {
        Write-Log "DACLs are enforced for this account - the fixture can arm normally." 'OK'
    } else {
        Write-Log "This account currently bypasses DACLs ($($enf.Detail))." 'WARN'
        Write-Log "Temporarily dropping the privileges responsible, for this process only..." 'STEP'
        foreach ($pv in 'SeBackupPrivilege', 'SeRestorePrivilege') {
            if (Set-TokenPrivilege -Privilege $pv -Enable $false) {
                $privDropped += $pv
                Write-Log "  disabled $pv" 'OK'
            } else {
                Write-Log "  could not disable $pv (may simply not be held)" 'INFO'
            }
        }
        $enf = Test-AclEnforcement
        if ($enf.Enforced) {
            Write-Log "DACLs are now enforced. The self test can run on this machine." 'OK'
            Write-Log "NOTE: privileges are restored before cleanup and when this process exits." 'INFO'
        } else {
            Write-Log "Still bypassing DACLs after dropping privileges." 'WARN'
        }
    }

    try {
        Write-Log "Building test tree at $root" 'STEP'
        New-Item -ItemType Directory -Path $nested -Force | Out-Null
        New-Item -ItemType Directory -Path $open -Force | Out-Null

        "alpha"   | Out-File (Join-Path $locked 'a.txt') -Encoding UTF8
        "bravo"   | Out-File (Join-Path $nested 'b.txt') -Encoding UTF8
        "charlie" | Out-File (Join-Path $open   'c.txt') -Encoding UTF8

        $before = Get-SafeHashes -Base $root
        Write-Log ("Hashed {0} test files before the run." -f $before.Count) 'INFO'
        $unreadableBefore = @($before.Values | Where-Object { $_ -eq '(UNREADABLE)' }).Count
        if ($unreadableBefore -gt 0) {
            Write-Log "$unreadableBefore file(s) were already unreadable before locking - aborting." 'FAIL'
        }

        # A fabricated, unresolvable SID standing in for the dead machine's user.
        $ghost = New-Object System.Security.Principal.SecurityIdentifier(
            'S-1-5-21-1111111111-2222222222-3333333333-1001')

        # ------------------------------------------------------------------
        # ESCALATING FIXTURE
        #
        # The v6 diagnostics proved the ghost-only DACL applies perfectly:
        #     D:PAI(A;OICI;FA;;;S-1-5-21-1111111111-...)
        #     Protected=True, ACE count=1, no Administrators, no User
        # and yet Directory.GetFiles STILL SUCCEEDED. So a DACL that grants
        # this account nothing is not sufficient to deny it on every machine.
        #
        # Rather than assume why, the fixture now escalates and reports which
        # level was actually required:
        #   1. DACL grants only the ghost SID          (closest to the real fault)
        #   2. ...and ownership handed to the ghost SID (real drives: owner is
        #      the dead account, which is why admins get Access Denied at all)
        #   3. ...and an explicit Deny for this user and Administrators
        #
        # If even level 3 cannot deny, the environment itself is bypassing
        # DACLs - which is reported rather than papered over, because a test
        # that cannot reproduce the fault proves nothing.
        # ------------------------------------------------------------------
        function Set-FixtureLock {
            param([string[]]$Folders, $Ghost, [int]$Level)
            $notes = New-Object System.Collections.Generic.List[string]
            # Deepest first, so locking a parent never blocks reaching a child.
            foreach ($d in $Folders) {
                $acl = Get-Acl -LiteralPath $d
                $acl.SetAccessRuleProtection($true, $false)
                Set-Acl -LiteralPath $d -AclObject $acl

                $acl = Get-Acl -LiteralPath $d
                foreach ($r in @($acl.Access)) { [void]$acl.RemoveAccessRule($r) }
                $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
                            $Ghost, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))

                if ($Level -ge 3) {
                    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User
                    $admins = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
                    foreach ($who in @($me, $admins)) {
                        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule(
                                    $who, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Deny')))
                    }
                }
                Set-Acl -LiteralPath $d -AclObject $acl

                if ($Level -ge 2) {
                    # Handing ownership to a nonexistent SID needs SeRestorePrivilege.
                    try {
                        $o = Get-Acl -LiteralPath $d
                        $o.SetOwner($Ghost)
                        Set-Acl -LiteralPath $d -AclObject $o
                    } catch {
                        $notes.Add("could not set owner on $(Split-Path $d -Leaf): $($_.Exception.GetType().Name)")
                    }
                }
            }
            return , $notes
        }

        function Test-FixtureDenies {
            param([string]$P)
            try { [void][System.IO.Directory]::GetFiles($P); return $false }
            catch { return (Test-IsAccessDenied $_) }
        }

        $lockLevel = 0
        $lockNotes = @()
        foreach ($lvl in 1, 2, 3) {
            $lockNotes = Set-FixtureLock -Folders @($nested, $locked) -Ghost $ghost -Level $lvl
            if (Test-FixtureDenies -P $locked) { $lockLevel = $lvl; break }
            Write-Log "Fixture level $lvl did not deny access - escalating." 'WARN'
        }

        if ($lockLevel -gt 0) {
            Write-Log "Fixture armed at level $lockLevel." 'OK'
            if ($lockLevel -gt 1) {
                Write-Log "Level 1 (DACL grants nobody) was NOT enough on this machine." 'WARN'
                Write-Log "That is worth knowing: it means an elevated admin here can read" 'WARN'
                Write-Log "folders whose DACL grants them nothing." 'WARN'
            }
        }
        foreach ($n in $lockNotes) { Write-Log "  fixture note: $n" 'INFO' }

        # ---- 1. The fixture must genuinely deny access ----
        # Cross-checked two independent ways. If the scanner and a direct read
        # attempt disagree, the scanner is wrong and everything after it is
        # meaningless - so the run is gated on them agreeing.
        $denied = Get-DeniedPaths -Root $root -MaxDepth 6
        $directlyDenied = Test-FixtureDenies -P $locked

        if ($denied.Count -ge 1 -and $directlyDenied) {
            $fixtureOk = $true
            Add-Result 'Fixture denies access, and the scanner agrees' $true `
                "armed at level $lockLevel; $($denied.Count) denied path(s); direct probe also denied"
        } elseif ($directlyDenied -and $denied.Count -eq 0) {
            Add-Result 'Fixture denies access, and the scanner agrees' $false `
                'SCANNER BUG: direct probe is denied but Get-DeniedPaths found 0. Everything downstream is unreliable.'
        } else {
            Add-Result 'Fixture denies access, and the scanner agrees' $false `
                'ENVIRONMENT CANNOT VERIFY - no lock level could deny this account' -Skip
            $script:EnvUnsuitable = $true
        }

        if (-not $fixtureOk) {
            # Dump enough state to fix this without another guess-and-run cycle.
            # A self test that cannot arm itself is worth nothing, and the
            # reason has to be visible rather than inferred.
            Write-Banner "FIXTURE DIAGNOSTICS - why the test could not arm itself" 'Yellow'
            Write-Log "Identity : $([Security.Principal.WindowsIdentity]::GetCurrent().Name)" 'INFO'
            Write-Log "Lock level reached : $lockLevel (0 = never denied)" 'INFO'
            Write-Log "Scanner  : $($denied.Count) denied path(s)" 'INFO'

            # SeBackupPrivilege bypasses DACLs entirely. If it is Enabled, no
            # ACL can lock this account out and the fixture cannot work here.
            Write-Log "" 'INFO'
            Write-Log "Token privileges that bypass ACLs:" 'STEP'
            try {
                $privOut = & whoami.exe /priv 2>&1 | Out-String
                $interesting = $privOut -split "`r?`n" |
                    Where-Object { $_ -match 'SeBackup|SeRestore|SeTakeOwnership|SeSecurity|SeChangeNotify' }
                if ($interesting) {
                    $interesting | ForEach-Object { Write-Log "    $($_.Trim())" 'INFO' }
                    if ($privOut -match 'SeBackupPrivilege\s+.*Enabled') {
                        Write-Log "  SeBackupPrivilege is ENABLED - this account bypasses all DACLs." 'WARN'
                        Write-Log "  No ACL can deny it, so the fault cannot be reproduced here." 'WARN'
                    }
                } else {
                    Write-Log "    (whoami /priv returned nothing matchable)" 'INFO'
                }
            } catch {
                Write-Log "    could not read privileges: $($_.Exception.Message)" 'WARN'
            }
            Write-Log "Probe    : $(if ($probeErr) { $probeErr } else { 'GetFiles succeeded - folder is NOT locked' })" 'INFO'

            foreach ($dp in @($root, $locked, $nested)) {
                Write-Log "" 'INFO'
                Write-Log "PATH: $dp" 'STEP'
                try {
                    $a = Get-Acl -LiteralPath $dp -ErrorAction Stop
                    Write-Log "  Owner     : $($a.Owner)" 'INFO'
                    Write-Log "  Protected : $($a.AreAccessRulesProtected)" 'INFO'
                    Write-Log "  ACE count : $(@($a.Access).Count)" 'INFO'
                    foreach ($ace in $a.Access) {
                        Write-Log ("    {0} | {1} | {2} | inherited={3}" -f `
                                $ace.IdentityReference, $ace.FileSystemRights, `
                                $ace.AccessControlType, $ace.IsInherited) 'INFO'
                    }
                    Write-Log "  SDDL      : $($a.Sddl)" 'INFO'
                } catch {
                    Write-Log "  Get-Acl failed: $($_.Exception.GetType().Name)" 'WARN'
                }
                foreach ($op in @('GetDirectories', 'GetFiles')) {
                    $res = 'OK'
                    try { [void][System.IO.Directory]::$op($dp) } catch { $res = $_.Exception.GetType().Name }
                    Write-Log "  Directory.$op : $res" 'INFO'
                }
            }
            Write-Log "" 'INFO'
            Write-Log "If the ACEs above still list the Administrators group, the fixture's own" 'WARN'
            Write-Log "ACL edit did not take - that is a bug in the TEST, not in the repair" 'WARN'
            Write-Log "logic. Either way, nothing below it has been verified." 'WARN'

            foreach ($t in @(
                    'Report mode changes no ACLs',
                    'DryRun makes no changes',
                    'Rescue reads through the broken ACLs (robocopy /B)',
                    'Rescue leaves source permissions completely unchanged',
                    'Rescue writes a before/after change report',
                    'Repair restores access',
                    'Permission backup written and non-empty',
                    'Owner-change manifest written',
                    'All file contents byte-identical after repair',
                    'Pre-existing (orphaned) ACE was NOT removed',
                    'Restore re-applies the saved DACLs')) {
                Add-Result $t $false 'prerequisite failed - not run, therefore NOT verified' -Skip
            }
        }

        # Everything below runs only once the fixture is armed. This was
        # previously guarded by a bare `return`, which exited the function
        # BEFORE the summary block - so no results table printed, and control
        # fell through into the main script, which then reported
        # "-Path is required for mode 'SelfTest'".
        if ($fixtureOk) {

        $common = @{ Depth = 6; SkipHealthCheck = $true; AllowSystemDriveForTesting = $true }

        # ---- 2. Report mode must not change anything ----
        $sddlBefore = @{}
        foreach ($d in @($root, $open, $locked)) {
            try { $sddlBefore[$d] = (Get-Acl -LiteralPath $d).Sddl } catch { $sddlBefore[$d] = '(unreadable)' }
        }

        $out = Invoke-Child -Tag 'report' -ScriptArgs ($common + @{
                Path = $root; Mode = 'Report'; BackupDir = (Join-Path $BackupDir 'report') })
        $ranReport = ($out -match 'READ-ONLY ASSESSMENT')

        $unchanged = $true
        foreach ($d in $sddlBefore.Keys) {
            $now = Get-SddlOrPlaceholder -ItemPath $d
            if ($now -ne $sddlBefore[$d]) { $unchanged = $false }
        }
        if ($ranReport) {
            Add-Result 'Report mode changes no ACLs' $unchanged 'SDDL compared before/after on 3 folders'
        } else {
            Add-Result 'Report mode changes no ACLs' $false 'the child never reached Report - see child-output\report.log'
        }

        # ---- 3. DryRun must not change anything ----
        $out = Invoke-Child -Tag 'dryrun' -ScriptArgs ($common + @{
                Path = $root; Mode = 'Repair'; DryRun = $true; Force = $true
                BackupDir = (Join-Path $BackupDir 'dryrun') })
        $ranDry = ($out -match 'DRY RUN')
        $stillDenied = Get-DeniedPaths -Root $root -MaxDepth 6
        if ($ranDry) {
            Add-Result 'DryRun makes no changes' ($stillDenied.Count -eq $denied.Count) `
                "denied count $($denied.Count) -> $($stillDenied.Count)"
        } else {
            Add-Result 'DryRun makes no changes' $false 'the child never reached DryRun - see child-output\dryrun.log'
        }

        # ---- 4. Rescue: recover the data without touching the source ----
        $rescueDest = Join-Path $env:TEMP ("FixDriveAccess_RescueOut_" + [guid]::NewGuid().ToString('N'))
        $rescueBd = Join-Path $BackupDir 'rescue'
        $sddlLockedBefore = Get-SddlOrPlaceholder -ItemPath $locked

        Invoke-Child -Tag 'rescue' -ScriptArgs ($common + @{
                Path = $root; Mode = 'Rescue'; Destination = $rescueDest
                Force = $true; BackupDir = $rescueBd }) | Out-Null

        $rescued = @(Get-ChildItem -LiteralPath $rescueDest -Recurse -File -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -in @('a.txt', 'b.txt', 'c.txt') })
        Add-Result 'Rescue reads through the broken ACLs (robocopy /B)' ($rescued.Count -eq 3) `
            "$($rescued.Count)/3 files recovered from locked folders"

        $sddlLockedAfter = Get-SddlOrPlaceholder -ItemPath $locked
        Add-Result 'Rescue leaves source permissions completely unchanged' `
            ($sddlLockedBefore -eq $sddlLockedAfter) 'compared SDDL of the locked folder'

        Add-Result 'Rescue writes a before/after change report' `
            (Test-Path (Join-Path $rescueBd 'CHANGE-REPORT.txt')) 'CHANGE-REPORT.txt'

        Remove-Item -LiteralPath $rescueDest -Recurse -Force -ErrorAction SilentlyContinue

        # ---- 5. Repair ----
        $bd = Join-Path $BackupDir 'repair'
        Invoke-Child -Tag 'repair' -ScriptArgs ($common + @{
                Path = $root; Mode = 'Repair'; Force = $true; BackupDir = $bd }) | Out-Null

        $afterDenied = Get-DeniedPaths -Root $root -MaxDepth 6
        Add-Result 'Repair restores access' ($afterDenied.Count -eq 0) `
            "$($afterDenied.Count) path(s) still denied"

        $aclFile = Join-Path $bd 'permissions.acl'
        $okBackup = (Test-Path $aclFile) -and ((Get-Item $aclFile -ErrorAction SilentlyContinue).Length -gt 0)
        Add-Result 'Permission backup written and non-empty' $okBackup $aclFile

        Add-Result 'Owner-change manifest written' (Test-Path (Join-Path $bd 'owner-changes.csv')) 'owner-changes.csv'

        # ---- 6. No file content touched ----
        $after = Get-SafeHashes -Base $root
        $intact = $true; $detail = "$($before.Count) files verified by SHA256"
        foreach ($k in $before.Keys) {
            if (-not $after.ContainsKey($k)) { $intact = $false; $detail = "missing $k"; break }
            if ($after[$k] -eq '(UNREADABLE)') { $intact = $false; $detail = "still unreadable after repair: $k"; break }
            if ($after[$k] -ne $before[$k]) { $intact = $false; $detail = "content changed: $k"; break }
        }
        Add-Result 'All file contents byte-identical after repair' $intact $detail

        # ---- 7. The orphaned ACE must survive ----
        $sddlNow = Get-SddlOrPlaceholder -ItemPath $locked -Placeholder ''
        Add-Result 'Pre-existing (orphaned) ACE was NOT removed' `
            ($sddlNow -match 'S-1-5-21-1111111111') `
            'the ghost SID should still be present - we add, never replace'

        # ---- 8. Restore genuinely puts the old DACLs back ----
        if ($okBackup) {
            Invoke-Child -Tag 'restore' -ScriptArgs @{
                Path = $root; Mode = 'Restore'; RestoreFrom = $aclFile
                Force = $true; AllowSystemDriveForTesting = $true
                BackupDir = (Join-Path $BackupDir 'restore') } | Out-Null
            $restoredDenied = Get-DeniedPaths -Root $root -MaxDepth 6
            Add-Result 'Restore re-applies the saved DACLs' ($restoredDenied.Count -ge 1) `
                "access became restricted again ($($restoredDenied.Count) denied) - proves the backup is real"
        } else {
            Add-Result 'Restore re-applies the saved DACLs' $false 'no usable backup file to restore from' -Skip
        }

        }
    } catch {
        Add-Result 'Self test completed without an unhandled error' $false `
            "$($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    } finally {
        # RESTORE PRIVILEGES FIRST. Cleanup has to take ownership of folders
        # that were deliberately made unreadable; without SeRestorePrivilege
        # back in place that can fail and strand a locked folder in %TEMP%
        # that nothing can delete. This runs before any cleanup, and runs
        # even if the test threw.
        if ($privDropped.Count -gt 0) {
            Write-Log "Restoring temporarily dropped privileges..." 'STEP'
            foreach ($pv in $privDropped) {
                if (Set-TokenPrivilege -Privilege $pv -Enable $true) {
                    Write-Log "  re-enabled $pv" 'OK'
                } else {
                    Write-Log "  FAILED to re-enable $pv - close this PowerShell window." 'FAIL'
                    Write-Log "  The change is process-local, so a new window is unaffected." 'FAIL'
                }
            }
        }

        Write-Log "Cleaning up $root" 'STEP'
        # The only Remove-Item calls in this script are here, and they are
        # fenced to %TEMP%. If that assertion ever fails, delete nothing.
        $safeToClean = $false
        try {
            $safeToClean = (Test-PathWithin -Candidate $root -Parent $env:TEMP) -and
                -not $root.Equals((Get-NormalizedFileSystemPath $env:TEMP), [StringComparison]::OrdinalIgnoreCase)
        } catch { }

        if (-not $safeToClean) {
            Write-Log "Refusing to clean up: '$root' is not under %TEMP%. Remove it manually." 'FAIL'
        } else {
            try {
                # This is the ONLY use of the destructive "takeown /R /D Y"
                # form. It is intentional here: the target is a disposable
                # %TEMP% folder this function created seconds ago, and we
                # want the aggressive behaviour because we are deleting it.
                # It is not reachable for a real drive.
                Invoke-Native -Exe 'takeown.exe' -Arguments @('/F', $root, '/R', '/D', 'Y', '/A') -Quiet -AlwaysRun | Out-Null
                Invoke-Native -Exe 'icacls.exe' -Arguments @($root, '/grant', 'BUILTIN\Administrators:(OI)(CI)F', '/T', '/C', '/Q') -Quiet -AlwaysRun | Out-Null
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
                if (Test-Path $root) {
                    Write-Log "Could not fully remove $root" 'FAIL'
                    Write-Log "It contains deliberately locked folders. Remove manually with:" 'WARN'
                    Write-Log "    takeown /F `"$root`" /R /D Y /A" 'WARN'
                    Write-Log "    icacls `"$root`" /grant Administrators:(OI)(CI)F /T /C /Q" 'WARN'
                    Write-Log "    Remove-Item -LiteralPath `"$root`" -Recurse -Force" 'WARN'
                } else { Write-Log "Test folder removed." 'OK' }
            } catch { Write-Log "Cleanup issue: $($_.Exception.Message). Remove $root manually." 'WARN' }
        }
    }

    Write-Banner "SELF TEST RESULTS"
    $results | Format-Table -AutoSize Status, Test, Detail | Out-String -Width 200 | Write-Host

    $failed  = @($results | Where-Object { $_.Status -eq 'FAIL' })
    $skipped = @($results | Where-Object { $_.Status -eq 'SKIP' })

    Write-Log "Child process output was kept at: $childLogs" 'INFO'

    if ($failed.Count -eq 0 -and $skipped.Count -eq 0) {
        Write-Log "All $($results.Count) checks passed. The safeguards behave as documented." 'OK'
        exit 0
    }

    if ($script:EnvUnsuitable) {
        Write-Banner "THIS MACHINE CANNOT RUN THE SELF TEST" 'Yellow'
        Write-Log "Not a script defect, and not a defect in the repair logic either." 'WARN'
        Write-Log "" 'INFO'
        Write-Log "The test could not create a folder this account is unable to read." 'WARN'
        Write-Log "It escalated to a protected DACL with an explicit Deny for both this" 'WARN'
        Write-Log "user and BUILTIN\Administrators, with ownership handed to a foreign" 'WARN'
        Write-Log "SID, and the folder was still readable. Accounts with" 'WARN'
        Write-Log "SeBackupPrivilege enabled behave this way; it is common on recovery" 'WARN'
        Write-Log "and technician builds." 'WARN'
        Write-Log "" 'INFO'
        Write-Log "TWO CONSEQUENCES, and the second one matters more:" 'STEP'
        Write-Log "  1. The safeguards remain UNVERIFIED. Run -Mode SelfTest on an" 'WARN'
        Write-Log "     ordinary Windows install to verify them." 'WARN'
        Write-Log "  2. -Mode Report run from THIS session cannot detect the fault on a" 'FAIL'
        Write-Log "     client drive either. It would report 'nothing denies access' for" 'FAIL'
        Write-Log "     a drive the customer cannot read. Never clear a drive from here." 'FAIL'
        Write-Log "" 'INFO'
        Write-Log "The silver lining: an account that ignores ACLs is exactly what you" 'OK'
        Write-Log "want for -Mode Rescue. Copying the data off from this session will" 'OK'
        Write-Log "read straight through orphaned SIDs without altering the source." 'OK'
        exit 2
    }
    if ($failed.Count -gt 0) {
        Write-Log "$($failed.Count) check(s) FAILED. Do not use this on client drives yet." 'FAIL'
    }
    if ($skipped.Count -gt 0) {
        Write-Log "$($skipped.Count) check(s) were SKIPPED. Skipped is NOT passed - those" 'WARN'
        Write-Log "safeguards are unverified on this machine." 'WARN'
    }
    exit 1
}

# =================================================================== main ====

# Run with no arguments at all: show usage rather than a bare "-Path is
# required" error. Deliberately checks for ZERO bound parameters, so any real
# invocation - including every self-test child, which always passes several -
# falls straight through to the normal logic below.
if ($PSBoundParameters.Count -eq 0) {
    Write-Host ""
    Write-Host "  Fix-DriveAccess.ps1  -  version $script:ScriptVersion" -ForegroundColor Cyan
    Write-Host "  Restores access to external drives owned by SIDs from a dead machine." -ForegroundColor Gray
    Write-Host ""
    Write-Host "  VERIFY THE SCRIPT FIRST (no drive needed, touches only %TEMP%)" -ForegroundColor Yellow
    Write-Host "    .\Fix-DriveAccess.ps1 -Mode SelfTest"
    Write-Host ""
    Write-Host "  RECOMMENDED FOR CLIENT DATA - copies off, never writes to the source" -ForegroundColor Green
    Write-Host "    .\Fix-DriveAccess.ps1 -Path E:\ -Mode Rescue -Destination F:\Recovered -DryRun"
    Write-Host "    .\Fix-DriveAccess.ps1 -Path E:\ -Mode Rescue -Destination F:\Recovered"
    Write-Host ""
    Write-Host "  READ-ONLY ASSESSMENT - changes nothing" -ForegroundColor Gray
    Write-Host "    .\Fix-DriveAccess.ps1 -Path E:\"
    Write-Host ""
    Write-Host "  MODIFIES THE CLIENT'S DRIVE - only after a verified copy exists" -ForegroundColor Yellow
    Write-Host "    .\Fix-DriveAccess.ps1 -Path E:\ -Mode Repair -DryRun"
    Write-Host "    .\Fix-DriveAccess.ps1 -Path E:\ -Mode Repair"
    Write-Host ""
    Write-Host "  UNDO a repair (re-applies the saved DACLs)" -ForegroundColor Gray
    Write-Host "    .\Fix-DriveAccess.ps1 -Path E:\ -Mode Restore -RestoreFrom <permissions.acl>"
    Write-Host ""
    Write-Host "  Run elevated. If a drive shows any sign of hardware failure, stop and" -ForegroundColor DarkGray
    Write-Host "  image it first - permissions are the least of the problem on a dying disk." -ForegroundColor DarkGray
    Write-Host "  Full detail: Get-Help .\Fix-DriveAccess.ps1 -Full" -ForegroundColor DarkGray
    Write-Host ""
    exit 0
}

if (-not (Test-Elevated)) {
    Write-Host "ERROR: Must run from an elevated PowerShell session." -ForegroundColor Red
    exit 1
}

# SelfTest needs a log file but no target drive.
if ($Mode -eq 'SelfTest') {
    if ($WhatIfPreference) {
        [void]$PSCmdlet.ShouldProcess($env:TEMP, 'Create and run the disposable ACL self-test fixture')
        exit 0
    }
    $BackupDir = Join-Path $env:TEMP ("FixDriveAccess_SelfTestLog_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    $script:LogFile = Join-Path $BackupDir 'selftest.log'
    "=== SelfTest $(Get-Date) ===" | Out-File -LiteralPath $script:LogFile -Encoding UTF8
    Invoke-SelfTest
}

if (-not $Path) {
    Write-Host "ERROR: -Path is required for mode '$Mode'." -ForegroundColor Red
    exit 1
}

try {
    $Target = Get-NormalizedFileSystemPath $Path
    Assert-NoReparsePoint $Target
    if (-not (Get-Item -LiteralPath $Target -Force -ErrorAction Stop).PSIsContainer) {
        throw 'The source must be a directory or drive root.'
    }
} catch { Write-Host "ERROR: Invalid source '$Path': $($_.Exception.Message)" -ForegroundColor Red; exit 1 }

$DriveLetter = $null
if ($Target -match '^([A-Za-z]):') { $DriveLetter = $Matches[1].ToUpper() }
if (-not $DriveLetter -and $Mode -in @('Repair', 'Restore')) {
    Write-Host 'ERROR: Repair and Restore require a local drive-letter source for the system-drive guard.' -ForegroundColor Red
    exit 1
}

$sysLetter = ($env:SystemDrive -replace '[:\\]', '').ToUpper()
if ($DriveLetter -and $DriveLetter -eq $sysLetter) {
    # The only permitted exception is a self-test fixture under %TEMP%.
    # BOTH conditions are required: the caller must pass the switch AND the
    # path must resolve to somewhere beneath %TEMP%. Passing the switch alone
    # does not unlock C:\, C:\Users, or any other location on the system drive.
    $underTemp = $false
    try {
        $underTemp = (Test-PathWithin -Candidate $Target -Parent $env:TEMP) -and
            -not $Target.Equals((Get-NormalizedFileSystemPath $env:TEMP), [StringComparison]::OrdinalIgnoreCase)
    } catch { }

    if ($AllowSystemDriveForTesting -and $underTemp) {
        Write-Host "NOTE: system-drive guard relaxed for a %TEMP% self-test path." -ForegroundColor Magenta
    } else {
        Write-Host "ERROR: Refusing to operate on the system drive ($env:SystemDrive)." -ForegroundColor Red
        Write-Host "       This script is for external and secondary drives only." -ForegroundColor Red
        exit 1
    }
}

$looksBootable = Test-Path (Join-Path $Target 'Windows\System32\config\SYSTEM') -ErrorAction SilentlyContinue

$volLabel = if ($DriveLetter) { $DriveLetter } else { 'path' }
try {
    $vv = Get-Volume -DriveLetter $DriveLetter -ErrorAction Stop
    if ($vv.FileSystemLabel) { $volLabel = ($vv.FileSystemLabel -replace '[^\w\-]', '_') }
} catch { }

if ($WhatIfPreference) {
    # This must precede log creation, diagnostic ACL probes and snapshots.
    # In particular, Rescue's native /L preview is reserved for -DryRun;
    # PowerShell -WhatIf never launches a child process.
    $previewTarget = $Target
    $previewAction = 'Repair access (backup first)'
    if ($Mode -eq 'Rescue') {
        if (-not $Destination) {
            Write-Host 'ERROR: -Destination is required for Rescue mode.' -ForegroundColor Red
            exit 1
        }
        $previewTarget = $Destination
        $previewAction = "Rescue files from $Target"
    } elseif ($Mode -eq 'Restore') {
        if (-not $RestoreFrom -or -not (Test-Path -LiteralPath $RestoreFrom)) {
            Write-Host 'ERROR: -RestoreFrom must name an existing permission backup.' -ForegroundColor Red
            exit 1
        }
        $previewAction = "Restore saved DACLs from $RestoreFrom"
    } elseif ($Mode -eq 'Report') {
        $previewAction = 'Assess directory access and write diagnostic artefacts'
    }
    [void]$PSCmdlet.ShouldProcess($previewTarget, $previewAction)
    exit 0
}

if (-not $BackupDir) {
    $BackupDir = Join-Path ([Environment]::GetFolderPath('Desktop')) `
    ("DriveAccessBackups\{0}_{1}_{2}" -f $volLabel, (Get-Date -Format 'yyyyMMdd_HHmmss'),
        ([guid]::NewGuid().ToString('N').Substring(0, 8)))
}
try {
    $BackupDir = Get-NormalizedFileSystemPath $BackupDir
    Assert-NoReparsePoint $BackupDir
    if (Test-PathWithin -Candidate $BackupDir -Parent $Target) {
        throw 'BackupDir must be outside the source so logging cannot modify client data.'
    }
    # Never truncate the input ACL backup when Restore reuses a previous run's
    # output folder. Each run must retain its own independent artefacts.
    foreach ($name in @('run.log', 'permissions.acl', 'owner-changes.csv', 'CHANGE-REPORT.txt',
            'permissions-BEFORE.csv', 'permissions-AFTER.csv',
            'source-permissions-BEFORE.csv', 'source-permissions-AFTER.csv')) {
        if (Test-Path -LiteralPath (Join-Path $BackupDir $name)) {
            throw "BackupDir already contains '$name'. Choose a fresh run folder."
        }
    }
    if ($Mode -eq 'Rescue') {
        if (-not $Destination) { throw '-Destination is required for Rescue mode.' }
        $Destination = Get-NormalizedFileSystemPath $Destination
        Assert-NoReparsePoint $Destination
        if ((Test-PathWithin -Candidate $Destination -Parent $Target) -or
            (Test-PathWithin -Candidate $Target -Parent $Destination)) {
            throw 'Source and destination must not overlap. Choose a separate recovery folder.'
        }
        if ((Test-PathWithin -Candidate $BackupDir -Parent $Destination) -or
            (Test-PathWithin -Candidate $Destination -Parent $BackupDir)) {
            throw 'BackupDir and Destination must not overlap. Keep logs separate from recovered files.'
        }
        Assert-EmptyRescueDestination $Destination
    }
    if ($Mode -eq 'Restore') {
        if (-not $RestoreFrom) { throw '-RestoreFrom is required for Restore mode.' }
        $RestoreFrom = Get-NormalizedFileSystemPath $RestoreFrom
        Assert-NoReparsePoint $RestoreFrom
        if (-not (Test-Path -LiteralPath $RestoreFrom -PathType Leaf)) {
            throw "ACL backup file not found: $RestoreFrom"
        }
    }
} catch { Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null

$script:LogFile = Join-Path $BackupDir 'run.log'
$AclBackupFile = Join-Path $BackupDir 'permissions.acl'
$OwnerManifest = Join-Path $BackupDir 'owner-changes.csv'

"=== Fix-DriveAccess $(Get-Date)  Target=$Target  Mode=$Mode  DryRun=$script:DryRun ===" |
    Out-File -LiteralPath $script:LogFile -Encoding UTF8

# icacls requires numeric SIDs to be prefixed with '*'
$Grantees = @('BUILTIN\Administrators') + $GrantTo |
    Select-Object -Unique |
    ForEach-Object { if ($_ -match '^S-1-') { "*$_" } else { $_ } }

# ============================================================ RESTORE MODE ===

if ($Mode -eq 'Restore') {
    Write-Banner "RESTORE - re-applying saved DACLs"
    if (-not $RestoreFrom) { Write-Log "-RestoreFrom is required." 'FAIL'; exit 1 }
    if (-not (Test-Path -LiteralPath $RestoreFrom)) { Write-Log "Not found: $RestoreFrom" 'FAIL'; exit 1 }

    Write-Log "Target : $Target" 'STEP'
    Write-Log "Backup : $RestoreFrom" 'STEP'
    Write-Log "icacls /restore re-applies DACLs only. Ownership is not reverted -" 'WARN'
    Write-Log "see owner-changes.csv in the backup folder for the original owners." 'WARN'

    if (-not $script:DryRun) {
        if (-not $PSCmdlet.ShouldProcess($Target, "Restore saved DACLs from $RestoreFrom")) {
            Write-Log "Restore was not performed." 'INFO'; exit 0
        }
        if (-not $Force -and (Read-Host "Type YES to restore") -ne 'YES') {
            Write-Log "Aborted." 'FAIL'; exit 1
        }
    }

    # Verified against MS docs: /save is taken on "<dir>\*" and /restore is
    # applied to "<dir>" - the parent of the relative entries in the file.
    $rc = Invoke-Native -Exe 'icacls.exe' -Arguments @($Target, '/restore', $RestoreFrom, '/C', '/L')
    if ($rc -eq 0) { Write-Log "DACLs restored." 'OK' } else { Write-Log "icacls returned $rc - see log." 'WARN' }
    exit $(if ($rc -eq 0) { 0 } else { 1 })
}

# ============================================================ REPORT PHASE ===

Write-Banner "READ-ONLY ASSESSMENT"
Write-Log "Version     : $script:ScriptVersion" 'STEP'
Write-Log "Script      : $PSCommandPath" 'STEP'
Write-Log "Target      : $Target" 'STEP'
Write-Log "Mode        : $Mode$(if ($script:DryRun) { '  (DRY RUN)' })" 'STEP'
Write-Log "Scan depth  : $Depth" 'STEP'
Write-Log "Backup dir  : $BackupDir" 'STEP'

if ($looksBootable) {
    Write-Log "This volume contains a Windows installation. Treat as data recovery only." 'WARN'
}

$health = $null
if (-not $SkipHealthCheck) {
    Write-Log "Hardware check (nothing is written)..." 'STEP'
    $health = Test-DriveHealth -Letter $DriveLetter
    foreach ($r in $health.Reasons) { Write-Log $r 'WARN' }

    # The verdict must never contradict the warnings printed immediately above
    # it. An earlier build logged a controller error from the event log and
    # then said "No hardware red flags" three lines later - the kind of output
    # a tech skims past on the way to starting a copy.
    if (-not $health.Safe) {
        Write-Log "VERDICT: hardware faults detected - see above." 'FAIL'
    } elseif ($health.Concern -or $health.Reasons.Count -gt 0) {
        Write-Log "VERDICT: $($health.Reasons.Count) concern(s) noted above. This drive is NOT" 'WARN'
        Write-Log "cleared. Read them before proceeding - a controller error or an" 'WARN'
        Write-Log "unexplained event-log entry is a reason to image the drive first." 'WARN'
    } elseif ($health.Unknown) {
        Write-Log "VERDICT: no faults found, but health could NOT be fully determined." 'WARN'
        Write-Log "Absence of evidence is not a clean bill of health." 'WARN'
    } else {
        Write-Log "VERDICT: no hardware red flags, and health data was available." 'OK'
    }
} else { Write-Log "Health check skipped by request." 'WARN' }

# Can a DACL actually stop this account here? If not, the scan below is
# incapable of finding anything and a clean result means nothing.
Write-Log "Checking whether DACLs are enforced for this account..." 'STEP'
$aclEnf = Test-AclEnforcement
if ($aclEnf.Enforced) {
    Write-Log "DACLs are enforced - scan results are meaningful." 'OK'
} else {
    Write-Banner "WARNING - THIS ACCOUNT BYPASSES FILE PERMISSIONS" 'Red'
    Write-Log "Probe result: $($aclEnf.Detail)." 'FAIL'
    Write-Log "" 'INFO'
    Write-Log "This session can read files regardless of their ACLs. Observed on" 'FAIL'
    Write-Log "accounts with SeBackupPrivilege enabled, and typical of recovery and" 'FAIL'
    Write-Log "technician environments." 'FAIL'
    Write-Log "" 'INFO'
    Write-Log "CONSEQUENCE: a scan from this session CANNOT detect the fault. If it" 'FAIL'
    Write-Log "reports 'nothing denies access', that tells you about THIS account, not" 'FAIL'
    Write-Log "about the drive. The customer, on a normal account, may still be locked" 'FAIL'
    Write-Log "out of every folder on it." 'FAIL'
    Write-Log "" 'INFO'
    Write-Log "Do NOT clear a drive as healthy from this session. Either:" 'WARN'
    Write-Log "  - run Report from a normal Windows install with a standard account, or" 'WARN'
    Write-Log "  - skip diagnosis entirely and use -Mode Rescue, which does not care" 'WARN'
    Write-Log "    about ACLs and never modifies the source drive." 'WARN'
    Write-Log "" 'INFO'
}

Write-Log "Scanning for folders that deny access (read-only)..." 'STEP'
$denied = Get-DeniedPaths -Root $Target -MaxDepth $Depth
$preflightScanIssues = @($script:ScanIssues | ForEach-Object { $_ })
$preflightScanErrors = @($preflightScanIssues | Where-Object { $_.Kind -eq 'Error' }).Count
foreach ($issue in $preflightScanIssues) {
    Write-Log "Scan $($issue.Kind): $($issue.Path) - $($issue.Message)" 'WARN'
}
if ($preflightScanErrors -gt 0) {
    Write-Log "The access scan is incomplete. Unreadable locations cannot be treated as accessible." 'FAIL'
}
if ($denied.Count -eq 0 -and $preflightScanIssues.Count -eq 0) {
    Write-Log "Nothing denies access at depth $Depth." 'OK'
} elseif ($denied.Count -eq 0) {
    Write-Log "No access denials were observed in scanned directories; see the excluded or unreadable locations above." 'WARN'
}
else {
    Write-Log "$($denied.Count) location(s) deny access:" 'WARN'
    $denied | Select-Object -First 25 | ForEach-Object { Write-Log "    $_" 'WARN' }
    if ($denied.Count -gt 25) { Write-Log "    ... and $($denied.Count - 25) more" 'WARN' }
}

Write-Log "Checking for SIDs from the old machine..." 'STEP'
$orphans = Get-OrphanSidSummary -Root $Target -MaxDepth $Depth
if ($orphans.Count -gt 0) {
    Write-Log "$($orphans.Count) unresolvable SID(s):" 'INFO'
    foreach ($k in ($orphans.Keys | Sort-Object)) { Write-Log ("    {0}  (x{1})" -f $k, $orphans[$k]) 'INFO' }
    Write-Log "These are harmless on their own. They only matter where they are the" 'INFO'
    Write-Log "only entry granting access - which is what the denied-path scan found." 'INFO'
} else { Write-Log "No orphaned SIDs found." 'OK' }

$longPaths = Get-LongPaths -Root $Target -MaxDepth $Depth
if ($longPaths.Count -gt 0) {
    Write-Log "$($longPaths.Count) path(s) at or over 250 characters. icacls and takeown" 'WARN'
    Write-Log "may skip these. They are listed in the log." 'WARN'
    $longPaths | ForEach-Object { Add-Content -LiteralPath $script:LogFile -Value "LONGPATH: $_" }
}

if ($Mode -eq 'Report') {
    Write-Banner "REPORT COMPLETE - NOTHING WAS CHANGED" 'Green'
    if ($denied.Count -gt 0) {
        Write-Log "Recommended for client data - copies the data off WITHOUT altering" 'STEP'
        Write-Log "a single permission on the source drive:" 'STEP'
        Write-Log "    .\Fix-DriveAccess.ps1 -Path '$Target' -Mode Rescue -Destination 'D:\Recovered'" 'STEP'
        Write-Log "" 'INFO'
        Write-Log "Only if the original drive itself must be fixed in place, preview with:" 'STEP'
        Write-Log "    .\Fix-DriveAccess.ps1 -Path '$Target' -Mode Repair -DryRun" 'STEP'
    } elseif ($preflightScanErrors -gt 0) {
        Write-Log "The access scan was incomplete. Resolve the scan errors before deciding whether repair is needed." 'FAIL'
    } elseif ($preflightScanIssues.Count -gt 0) {
        Write-Log "Reparse points were excluded from the scan. This result does not assess their targets." 'WARN'
    } elseif (-not $aclEnf.Enforced) {
        Write-Log "The scan found nothing - but see the warning above. This account" 'FAIL'
        Write-Log "bypasses file permissions, so a clean result here is NOT evidence" 'FAIL'
        Write-Log "that the drive is fine. This drive has NOT been cleared." 'FAIL'
        Write-Log "Re-scan from a normal account, or just use -Mode Rescue." 'WARN'
    } else {
        Write-Log "No directory-listing denials were observed within the scan depth." 'OK'
        Write-Log "Individual file access is not tested. File ACLs, EFS encryption," 'INFO'
        Write-Log "attributes, locks or hardware faults can still prevent files opening." 'INFO'
    }
    Write-Log "Log: $script:LogFile" 'INFO'
    exit $(if ($preflightScanErrors -gt 0) { 1 } else { 0 })
}

# ============================================================ RESCUE MODE ====

if ($Mode -eq 'Rescue') {
    Write-Banner "RESCUE - read-only copy using robocopy backup mode"

    if (-not $Destination) {
        Write-Log "-Destination is required for Rescue mode." 'FAIL'
        Write-Log "  Example: -Destination 'D:\Recovered\ClientName'" 'INFO'
        exit 1
    }

    # Paths and overlap were checked before creating any run artefacts.
    $destFull = $Destination

    Write-Log "Source      : $Target   (READ ONLY)" 'STEP'
    Write-Log "Destination : $Destination" 'STEP'
    Write-Log "" 'INFO'
    Write-Log "Microsoft's robocopy documentation states that /B copies in backup mode," 'INFO'
    Write-Log "where robocopy 'overrides file and folder permission settings (ACLs),'" 'INFO'
    Write-Log "using SeBackupPrivilege. It reads straight through the dead machine's" 'INFO'
    Write-Log "SIDs. Nothing on the source drive is modified - no ownership change, no" 'INFO'
    Write-Log "ACL change, no attribute change." 'OK'
    Write-Log "" 'INFO'
    Write-Log "/MIR, /MOV, /MOVE and /PURGE are never used by this script. Those are the" 'OK'
    Write-Log "robocopy switches that delete, and they are the reason robocopy has a" 'OK'
    Write-Log "reputation for wiping data. They are not present in the command below." 'OK'

    if ($CopySecurity) {
        Write-Log "" 'INFO'
        Write-Log "-CopySecurity is ON: /COPYALL will carry the ACLs and owner across, which" 'WARN'
        Write-Log "reproduces the orphaned SIDs at the destination. Usually not what you want." 'WARN'
    }

    # Free-space sanity check.
    try {
        $srcSize = (Get-Volume -DriveLetter $DriveLetter -ErrorAction Stop)
        $used = $srcSize.Size - $srcSize.SizeRemaining
        $destRoot = [System.IO.Path]::GetPathRoot($destFull)
        $destVol = Get-Volume -DriveLetter $destRoot.Substring(0, 1) -ErrorAction Stop
        Write-Log ("Space: need up to {0:N1} GB, destination has {1:N1} GB free" -f `
            ($used / 1GB), ($destVol.SizeRemaining / 1GB)) 'INFO'
        if ($destVol.SizeRemaining -lt $used) {
            Write-Log "Destination may not have enough free space." 'WARN'
        }
    } catch { Write-Log "Could not verify free space on the destination." 'WARN' }

    # Snapshot the source permissions BEFORE, so we can prove nothing changed.
    $snapBefore = Join-Path $BackupDir 'source-permissions-BEFORE.csv'
    Write-Log "Recording source permissions before the copy..." 'STEP'
    Save-PermissionSnapshot -Root $Target -MaxDepth $Depth -OutFile $snapBefore -Stage 'before-rescue' | Out-Null

    # Deliberately NOT using /LOG or /TEE. Those take a path glued onto the
    # switch, which cannot be quoted safely when the path contains a space
    # (e.g. C:\Users\Jon Smith\Desktop\...). Invoke-Native already streams
    # robocopy's stdout into run.log, so nothing is lost.
    $roboArgs = @($Target, $Destination, '/E', '/B', '/R:1', '/W:2', '/XJ', '/NP', '/NDL')

    if ($CopySecurity) { $roboArgs += '/COPYALL' } else { $roboArgs += '/COPY:DAT' }

    # Copying from a volume root drags in these two, which always throw errors
    # and are never wanted in a client rescue.
    if ($Target -match '^[A-Za-z]:\\$') {
        $roboArgs += @('/XD', (Join-Path $Target 'System Volume Information'),
            (Join-Path $Target '$RECYCLE.BIN'))
        Write-Log "Note: copying from a volume root. Microsoft's robocopy documentation" 'WARN'
        Write-Log "warns that the DESTINATION folder inherits the hidden and system" 'WARN'
        Write-Log "attributes in this case. If the copy looks empty in Explorer afterwards," 'WARN'
        Write-Log "that is why - clear them with: attrib -h -s `"$Destination`"" 'WARN'
        Write-Log "System Volume Information and `$RECYCLE.BIN are excluded." 'INFO'
    }

    if ($script:DryRun) { $roboArgs += '/L' }   # /L = list only, copies nothing

    Write-Log "" 'INFO'
    Write-Log "Command:" 'STEP'
    Write-Log "  robocopy $($roboArgs -join ' ')" 'INFO'
    Write-Log "  /E  include empty dirs    /B  backup mode (reads through ACLs)" 'INFO'
    Write-Log "  /XJ skip junction points  /COPY:DAT data, attributes, timestamps" 'INFO'
    Write-Log "  /R:1 /W:2  fail fast on bad sectors rather than retrying a million times" 'INFO'
    Write-Log "             (robocopy's default is /R:1000000 /W:30 - hours per bad file)" 'INFO'
    if ($script:DryRun) { Write-Log "  /L  LIST ONLY - nothing will actually be copied" 'DRY' }

    if (-not $script:DryRun) {
        if (-not $PSCmdlet.ShouldProcess($Destination, "Rescue files from $Target")) {
            Write-Log "Rescue was not performed." 'INFO'; exit 0
        }
        if (-not $Force -and (Read-Host "Type YES to start the copy") -ne 'YES') {
            Write-Log "Aborted." 'FAIL'; exit 1
        }
    }

    # Recheck after snapshots and confirmation; a technician may have selected
    # or populated the destination while the source scan was running.
    try {
        Assert-EmptyRescueDestination $Destination
    } catch {
        Write-Log "Rescue destination validation failed: $($_.Exception.Message)" 'FAIL'
        exit 1
    }
    $swR = [System.Diagnostics.Stopwatch]::StartNew()
    # AlwaysRun: robocopy's own /L flag provides the dry run, so let it execute.
    $rc = Invoke-Native -Exe 'robocopy.exe' -Arguments $roboArgs -AlwaysRun
    $swR.Stop()

    # Verified against MS docs: robocopy exit codes 0-7 are success variants,
    # 8 and above mean at least one failure. Treating 1 as an error is a
    # classic scripting mistake.
    Write-Banner "RESCUE RESULT"
    Write-Log "robocopy exit code: $rc" 'INFO'
    if ($rc -eq 0) { Write-Log "No files needed copying (destination already current)." 'OK' }
    elseif ($rc -lt 8) { Write-Log "Copy completed successfully (codes 0-7 are success)." 'OK' }
    else {
        Write-Log "At least one file failed to copy (code >= 8)." 'FAIL'
        Write-Log "Review run.log in the artefacts folder. Repeated failures on the same" 'FAIL'
        Write-Log "files suggest bad" 'FAIL'
        Write-Log "sectors - stop and image the drive with ddrescue instead." 'FAIL'
    }

    # Prove the source was untouched.
    $sourceChanged = $false
    if (-not $script:DryRun) {
        $snapAfter = Join-Path $BackupDir 'source-permissions-AFTER.csv'
        Write-Log "Comparing observed source metadata within depth $Depth..." 'STEP'
        Save-PermissionSnapshot -Root $Target -MaxDepth $Depth -OutFile $snapAfter -Stage 'after-rescue' | Out-Null

        $diff = Compare-PermissionSnapshots -BeforeCsv $snapBefore -AfterCsv $snapAfter `
            -OutFile (Join-Path $BackupDir 'CHANGE-REPORT.txt')

        if ($diff.Vanished -eq 0 -and $diff.Appeared -eq 0 -and $diff.OwnerChanged -eq 0 -and
            $diff.SddlChanged -eq 0 -and $diff.AttributesChanged -eq 0) {
            Write-Log "VERIFIED: observed source permissions, ownership and attributes match" 'OK'
            Write-Log "the pre-copy snapshot within depth $Depth. File contents were not compared." 'OK'
        } else {
            $sourceChanged = $true
            Write-Log "Source changed unexpectedly: $($diff.OwnerChanged) owner, " 'FAIL'
            Write-Log "$($diff.SddlChanged) permission, $($diff.AttributesChanged) attribute, $($diff.Vanished) vanished, $($diff.Appeared) appeared. See CHANGE-REPORT.txt" 'FAIL'
        }
        Write-Log ("Elapsed: {0:hh\:mm\:ss}" -f $swR.Elapsed) 'INFO'
        Write-Log "" 'INFO'
        Write-Log "Next: verify the copy before returning the drive. Spot-check that the" 'STEP'
        Write-Log "client can open files at $Destination, and compare folder sizes." 'STEP'
    } else {
        Write-Banner "DRY RUN - robocopy /L listed files only, nothing was copied" 'Magenta'
    }

    Write-Log "Artefacts: $BackupDir" 'INFO'
    exit $(if ($rc -ge 8 -or $sourceChanged) { 1 } else { 0 })
}

# ============================================================ REPAIR PHASE ===

Write-Banner $(if ($script:DryRun) { "REPAIR - DRY RUN (nothing will be executed)" } else { "REPAIR" }) `
    $(if ($script:DryRun) { 'Magenta' } else { 'Cyan' })

Write-Log "You are about to modify the CLIENT'S drive. If the goal is simply to get" 'WARN'
Write-Log "the data back, -Mode Rescue copies it off without touching the source at" 'WARN'
Write-Log "all and is the safer choice. Repair is for when the drive itself must work." 'WARN'

if ($preflightScanIssues.Count -gt 0) {
    Write-Log "Repair refused: the scan encountered errors or reparse points. Recursive native permission changes could reach unassessed locations." 'FAIL'
    exit 1
}

if ($denied.Count -eq 0) {
    Write-Log "Nothing is denied. Exiting without any change." 'OK'
    exit 0
}

if ($health -and -not $health.Safe -and -not $script:DryRun) {
    Write-Log "The drive shows signs of hardware trouble:" 'FAIL'
    foreach ($r in $health.Reasons) { Write-Log "    $r" 'FAIL' }
    Write-Log "STOP. Image the drive first (ddrescue / HDDSuperClone) and work on the" 'FAIL'
    Write-Log "image. Re-run with -SkipHealthCheck only if you have already ruled this out." 'FAIL'
    exit 1
}

# The scan above stops at -Depth. Look for links at every depth that can be
# read now; folders that are still locked are checked again after unlocking.
Write-Log "Checking the whole folder tree for links (read-only)..." 'STEP'
$treeCheck = Get-TreeLinkCheck -Root $Target
if ($treeCheck.Links.Count -gt 0) {
    Write-Log "Repair refused: $($treeCheck.Links.Count) reparse point(s) found below the scan depth. Nothing was changed." 'FAIL'
    $treeCheck.Links | Select-Object -First 25 | ForEach-Object { Write-Log "    $_" 'FAIL' }
    exit 1
}

# Warn where taking ownership will not help.
$ownerRightsHits = @($denied | Where-Object { Test-OwnerRightsAce $_ })
if ($ownerRightsHits.Count -gt 0) {
    Write-Log "$($ownerRightsHits.Count) folder(s) carry an OWNER RIGHTS (S-1-3-4) ACE." 'WARN'
    Write-Log "Taking ownership will not grant the ability to edit their DACL." 'WARN'
}

Write-Log "" 'INFO'
Write-Log "Plan:" 'STEP'
Write-Log "  1. Export current DACLs   : icacls `"$Target*`" /save ... /T /C /L" 'INFO'
Write-Log "  2. ADD full control       : icacls <one denied folder> /grant <acct>:(OI)(CI)F /C /L" 'INFO'
Write-Log "                              (no :r, so existing entries are kept)" 'INFO'
Write-Log "  3. Only where still denied: takeown /F <one folder> /A" 'INFO'
Write-Log "                              (no /R and no /D - owner changes, ACL is not replaced)" 'INFO'
Write-Log "                              then record its SDDL, then grant on it" 'INFO'
Write-Log "                              repeat until no progress (max $MaxPasses passes)" 'INFO'
Write-Log "  4. Only if every folder can be listed and none is a link:" 'INFO'
Write-Log "                              icacls `"$Target`" /grant <acct>:(OI)(CI)F /T /C /L" 'INFO'
Write-Log "  5. Compare file counts and report" 'INFO'
Write-Log "" 'INFO'
Write-Log "No file content is read, written, moved or deleted at any point." 'OK'

if (-not $script:DryRun) {
    if (-not $PSCmdlet.ShouldProcess($Target, "Repair access (backup first)")) {
        Write-Log "Repair was not performed." 'INFO'; exit 0
    }
    if (-not $Force -and (Read-Host "Type YES to proceed") -ne 'YES') {
        Write-Log "Aborted by operator." 'FAIL'; exit 1
    }
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$repairCommandFailures = 0
$repairScanIncomplete = $false

# --- inventory + full permission snapshot BEFORE ---
Write-Log "Inventory before..." 'STEP'
$invBefore = Get-Inventory -Root $Target -MaxDepth $Depth
Write-Log ("  {0:N0} files, {1:N0} folders, {2:N2} GB visible" -f `
        $invBefore.Files, $invBefore.Dirs, ($invBefore.Bytes / 1GB)) 'INFO'

$snapBefore = Join-Path $BackupDir 'permissions-BEFORE.csv'
$snapAfter = Join-Path $BackupDir 'permissions-AFTER.csv'
Write-Log "Recording every owner, SDDL and attribute before any change..." 'STEP'
Save-PermissionSnapshot -Root $Target -MaxDepth $Depth -OutFile $snapBefore -Stage 'before-repair' | Out-Null

# --- step 1: back up DACLs ---
# MS doc example: icacls c:\windows\* /save aclfile /t   ->  icacls c:\windows\ /restore aclfile
Write-Log "Step 1: Exporting current permissions..." 'STEP'
$backupRc = Invoke-Native -Exe 'icacls.exe' -Arguments @((Join-Path $Target '*'), '/save', $AclBackupFile, '/T', '/C', '/L')

if (-not $script:DryRun) {
    if (-not (Test-Path -LiteralPath $AclBackupFile) -or (Get-Item $AclBackupFile).Length -eq 0) {
        Write-Log "Permission backup is missing or empty. Refusing to continue without a" 'FAIL'
        Write-Log "way back. See $script:LogFile for what icacls reported." 'FAIL'
        exit 1
    }
    if ($backupRc -ne 0) {
        Write-Log "The DACL export returned $backupRc. The backup is partial: previously unreadable items may be missing. Review run.log and the owner/SDDL manifest before relying on Restore." 'WARN'
    }
    Write-Log ("Backup: {0} ({1:N0} KB)" -f $AclBackupFile, ((Get-Item $AclBackupFile).Length / 1KB)) 'OK'
}

# Record the root's own ACL, which "\*" does not cover.
$ownerRows = New-Object System.Collections.Generic.List[psobject]
try {
    $rootAcl = Get-Acl -LiteralPath $Target
    $ownerRows.Add([pscustomobject]@{
            Path = $Target; Stage = 'root-before'; OriginalOwner = $rootAcl.Owner; Sddl = $rootAcl.Sddl
        })
} catch { }

# --- step 2: additive grant ---
if (-not $script:DryRun -and $ownerRows.Count -gt 0) {
    $ownerRows | Export-Csv -LiteralPath $OwnerManifest -NoTypeInformation -Encoding UTF8
}
# One folder at a time and never /T here: the contents of a denied folder are
# not known until it can be listed. /L makes icacls act on a symbolic link
# itself instead of its destination (icacls reference).
Write-Log "Step 2: Adding Full Control to each denied folder (existing entries preserved)..." 'STEP'
$grantArgs = @()
foreach ($g in $Grantees) { $grantArgs += @('/grant', "${g}:(OI)(CI)F") }
$folderGrantFailures = 0
foreach ($d in $denied) {
    if (-not (Test-OrdinaryFolder -LiteralPath $d)) {
        $folderGrantFailures++
        Write-Log "Skipped '$d': its attributes could not be read, or it is a link." 'WARN'
        continue
    }
    $grantRc = Invoke-Native -Exe 'icacls.exe' -Arguments (@($d) + $grantArgs + @('/C', '/Q', '/L')) -Quiet
    if ($grantRc -ne 0) { $folderGrantFailures++ }
}
if ($folderGrantFailures -gt 0) {
    $repairCommandFailures += $folderGrantFailures
    Write-Log "The permission grant did not succeed on $folderGrantFailures folder(s). Continuing the per-directory recovery; this run will report the command failure for review." 'WARN'
}

# --- step 3: iterative, per-directory ownership ---
$pass = 0
$remaining = if ($script:DryRun) { $denied } else { Get-DeniedPaths -Root $Target -MaxDepth $Depth }
if (-not $script:DryRun -and $script:ScanIssues.Count -gt 0) {
    $repairScanIncomplete = $true
    Write-Log "The post-grant scan is incomplete. Stopping further permission changes; review the scan diagnostics." 'FAIL'
    foreach ($issue in $script:ScanIssues) {
        Write-Log "Scan $($issue.Kind): $($issue.Path) - $($issue.Message)" 'WARN'
    }
}

if ($remaining.Count -eq 0 -and -not $repairScanIncomplete) {
    if ($repairCommandFailures -eq 0) {
        Write-Log "Access restored by the permission grant alone. No ownership changed." 'OK'
        Write-Log "This is the cleanest possible outcome." 'OK'
    } else {
        Write-Log "Scanned directories are accessible, but the permission grant reported errors. Review run.log." 'WARN'
    }
}

while ($remaining.Count -gt 0 -and $pass -lt $MaxPasses -and -not $repairScanIncomplete) {
    $pass++
    Write-Log "Step 3 (pass $pass): $($remaining.Count) folder(s) still denied." 'STEP'

    $i = 0
    foreach ($d in $remaining) {
        $i++
        Write-Log ("  [{0}/{1}] {2}" -f $i, $remaining.Count, $d) 'INFO'

        if (-not (Test-OrdinaryFolder -LiteralPath $d)) {
            $repairCommandFailures++
            Write-Log "Skipped '$d': its attributes could not be read, or it is a link." 'WARN'
            continue
        }

        $originalOwner = '(unreadable before takeown)'
        if (-not $script:DryRun) {
            $originalSddl = ''
            try {
                $originalAcl = Get-Acl -LiteralPath $d -ErrorAction Stop
                $originalOwner = $originalAcl.Owner
                $originalSddl = $originalAcl.Sddl
            } catch { }
            $ownerRows.Add([pscustomobject]@{
                    Path = $d; Stage = "pass$pass-before-takeown"
                    OriginalOwner = $originalOwner; Sddl = $originalSddl
                })
            # Persist before each change so interruption cannot lose the audit.
            $ownerRows | Export-Csv -LiteralPath $OwnerManifest -NoTypeInformation -Encoding UTF8
        }

        # NOT /R and NOT /D. Per Microsoft's takeown documentation, /D is only
        # valid with /R, and it is /D Y that replaces the directory ACL with
        # "user full control only". Without them, only the owner changes.
        # /A assigns to the Administrators group, which is portable.
        $takeownRc = Invoke-Native -Exe 'takeown.exe' -Arguments @('/F', $d, '/A') -Quiet
        if ($takeownRc -ne 0) {
            $repairCommandFailures++
            Write-Log "Ownership command failed for '$d' (exit $takeownRc). Review run.log." 'WARN'
        }

        # Now that we own it we hold implicit READ_CONTROL/WRITE_DAC, so the
        # pre-change ACL can finally be recorded before we modify it.
        if (-not $script:DryRun) {
            try {
                $a = Get-Acl -LiteralPath $d -ErrorAction Stop
                $ownerRows.Add([pscustomobject]@{
                        Path = $d; Stage = "pass$pass-before-grant"; OriginalOwner = $originalOwner; Sddl = $a.Sddl
                    })
            } catch {
                $ownerRows.Add([pscustomobject]@{
                        Path = $d; Stage = "pass$pass-unreadable"; OriginalOwner = '(unreadable)'; Sddl = '' })
            }
            $ownerRows | Export-Csv -LiteralPath $OwnerManifest -NoTypeInformation -Encoding UTF8
        }

        # This folder only. The scan after this pass looks at what it holds.
        $directoryGrantRc = Invoke-Native -Exe 'icacls.exe' -Arguments (@($d) + $grantArgs + @('/C', '/Q', '/L')) -Quiet
        if ($directoryGrantRc -ne 0) {
            $repairCommandFailures++
            Write-Log "Permission grant failed for '$d' (exit $directoryGrantRc). Review run.log." 'WARN'
        }
    }

    if ($script:DryRun) { Write-Log "  (dry run - stopping after one illustrative pass)" 'DRY'; break }

    $next = Get-DeniedPaths -Root $Target -MaxDepth $Depth
    if ($script:ScanIssues.Count -gt 0) {
        $repairScanIncomplete = $true
        Write-Log "The access scan is incomplete. Stopping further permission changes; review the scan diagnostics." 'FAIL'
        foreach ($issue in $script:ScanIssues) {
            Write-Log "Scan $($issue.Kind): $($issue.Path) - $($issue.Message)" 'WARN'
        }
        $remaining = $next
        break
    }
    # Unlocking one parent can reveal several locked children. A larger
    # count therefore does not mean the pass made no progress. Stop only
    # when the denied path set is unchanged; MaxPasses bounds other cases.
    $samePaths = ($next.Count -eq $remaining.Count)
    if ($samePaths) {
        foreach ($candidate in $next) {
            if ($remaining -notcontains $candidate) { $samePaths = $false; break }
        }
    }
    if ($samePaths) {
        Write-Log "No further progress on pass $pass - stopping the loop." 'WARN'
        $remaining = $next
        break
    }
    $remaining = $next
}

# --- step 4: recursive grant, only on a tree that is fully known ---
# This reaches files and folders that do not inherit from an unlocked parent.
Write-Log "Step 4: Adding Full Control to everything below the target..." 'STEP'
$runTreeGrant = $true
if ($script:DryRun) {
    Write-Log "  (a real run first checks that every folder can be listed and none is a link)" 'DRY'
} elseif ($repairScanIncomplete -or $remaining.Count -gt 0) {
    $runTreeGrant = $false
    Write-Log "Skipped: some folders could not be checked. Permissions already added to single folders stay in place." 'WARN'
} else {
    $treeCheck = Get-TreeLinkCheck -Root $Target
    if ($treeCheck.Links.Count -gt 0 -or $treeCheck.Unchecked.Count -gt 0) {
        $runTreeGrant = $false
        $repairScanIncomplete = $true
        Write-Log "Skipped: $($treeCheck.Links.Count) reparse point(s) and $($treeCheck.Unchecked.Count) folder(s) that could not be listed. Permissions already added to single folders stay in place." 'FAIL'
        $treeCheck.Links | Select-Object -First 25 | ForEach-Object { Write-Log "    link: $_" 'WARN' }
        $treeCheck.Unchecked | Select-Object -First 25 | ForEach-Object { Write-Log "    not listed: $_" 'WARN' }
    }
}
if ($runTreeGrant) {
    $grantRc = Invoke-Native -Exe 'icacls.exe' -Arguments (@($Target) + $grantArgs + @('/T', '/C', '/Q', '/L'))
    if ($grantRc -ne 0) {
        $repairCommandFailures++
        Write-Log "The recursive permission grant returned $grantRc. This run will report the command failure for review." 'WARN'
    }
}

if (-not $script:DryRun -and $ownerRows.Count -gt 0) {
    $ownerRows | Export-Csv -LiteralPath $OwnerManifest -NoTypeInformation -Encoding UTF8
    Write-Log "Owner/SDDL manifest: $OwnerManifest" 'OK'
}

# --- step 5: verify ---
$sw.Stop()

if ($script:DryRun) {
    Write-Banner "DRY RUN COMPLETE - NOTHING WAS EXECUTED" 'Magenta'
    Write-Log "Every command above was printed, not run. Re-run without -DryRun to apply." 'DRY'
    Write-Log "Log: $script:LogFile" 'INFO'
    exit 0
}

Write-Log "Step 5: Verifying..." 'STEP'
$final = Get-DeniedPaths -Root $Target -MaxDepth $Depth
if ($script:ScanIssues.Count -gt 0) {
    $repairScanIncomplete = $true
    foreach ($issue in $script:ScanIssues) {
        Write-Log "Final scan $($issue.Kind): $($issue.Path) - $($issue.Message)" 'WARN'
    }
}
$invAfter = Get-Inventory -Root $Target -MaxDepth $Depth

Write-Log "Recording permissions after the change and diffing..." 'STEP'
Save-PermissionSnapshot -Root $Target -MaxDepth $Depth -OutFile $snapAfter -Stage 'after-repair' | Out-Null
$diff = Compare-PermissionSnapshots -BeforeCsv $snapBefore -AfterCsv $snapAfter `
    -OutFile (Join-Path $BackupDir 'CHANGE-REPORT.txt')
$integrityFailed = ($diff.Vanished -gt 0 -or $invAfter.Files -lt $invBefore.Files -or
    $invAfter.Bytes -lt $invBefore.Bytes)

Write-Banner "RESULT"

Write-Log ("Permission changes : {0:N0} owner, {1:N0} ACL" -f $diff.OwnerChanged, $diff.SddlChanged) 'INFO'
Write-Log ("Newly visible items: {0:N0}" -f $diff.Appeared) 'INFO'
if ($diff.Vanished -eq 0) {
    Write-Log "Items that disappeared: 0 - nothing was lost." 'OK'
} else {
    Write-Log "$($diff.Vanished) ITEM(S) DISAPPEARED. This script does not delete." 'FAIL'
    Write-Log "Stop using the drive and read CHANGE-REPORT.txt now." 'FAIL'
}

Write-Log ("Files visible : {0:N0} before -> {1:N0} after" -f $invBefore.Files, $invAfter.Files) 'INFO'
Write-Log ("Folders       : {0:N0} before -> {1:N0} after" -f $invBefore.Dirs, $invAfter.Dirs) 'INFO'
Write-Log ("Bytes         : {0:N2} GB -> {1:N2} GB" -f ($invBefore.Bytes / 1GB), ($invAfter.Bytes / 1GB)) 'INFO'

if ($invAfter.Files -lt $invBefore.Files -or $invAfter.Bytes -lt $invBefore.Bytes) {
    Write-Log "FILE COUNT OR SIZE DECREASED. This should be impossible - this script never" 'FAIL'
    Write-Log "deletes. Stop, do not write to the drive again, and investigate immediately." 'FAIL'
} else {
    Write-Log "No decrease in observed file counts or byte totals within depth $Depth." 'OK'
}

if ($repairScanIncomplete) {
    Write-Log "Repair verification is incomplete because locations could not be scanned. This drive has not been cleared." 'FAIL'
} elseif ($integrityFailed) {
    Write-Log "Repair verification failed because items disappeared or visible file counts or bytes decreased. Review CHANGE-REPORT.txt." 'FAIL'
} elseif ($final.Count -eq 0 -and $repairCommandFailures -eq 0) {
        Write-Log "All scanned directories can be enumerated. Repair verification passed within depth $Depth." 'OK'
} elseif ($final.Count -eq 0) {
    Write-Log "Scanned directories are accessible, but $repairCommandFailures native command(s) reported errors. Review run.log; this run returns failure until those errors are assessed." 'FAIL'
} else {
    Write-Log "$($final.Count) location(s) still inaccessible:" 'FAIL'
    $final | Select-Object -First 15 | ForEach-Object { Write-Log "    $_" 'FAIL' }
    Write-Log "" 'INFO'
    Write-Log "Likely causes, in order:" 'INFO'
    Write-Log "  1. Path over 260 chars - robocopy the parent to a short path first." 'INFO'
    Write-Log "  2. OWNER RIGHTS (S-1-3-4) ACE blocking the owner's implicit rights." 'INFO'
    Write-Log "  3. Filesystem corruption - 'chkdsk ${DriveLetter}: /scan' is read-only, run that first." 'INFO'
    Write-Log "  4. EFS-encrypted files - need the original user's certificate; ownership cannot help." 'INFO'
    Write-Log "  5. Files locked by a running process." 'INFO'
}

Write-Host ""
Write-Log ("Elapsed: {0:mm\:ss}" -f $sw.Elapsed) 'INFO'
Write-Host ""
Write-Host "  TO RESTORE THE DESCENDANT DACLs SAVED IN THIS RUN (PARTIAL UNDO):" -ForegroundColor Yellow
Write-Host "    .\Fix-DriveAccess.ps1 -Path '$Target' -Mode Restore -RestoreFrom '$AclBackupFile'" -ForegroundColor Yellow
Write-Host ""
Write-Host "  Ownership changes are recorded in owner-changes.csv but are NOT reverted" -ForegroundColor Yellow
Write-Host "  by Restore. Keep $BackupDir until the client signs off." -ForegroundColor Yellow
Write-Host ""

exit $(if ($repairCommandFailures -gt 0 -or $repairScanIncomplete -or
        $final.Count -gt 0 -or $integrityFailed) { 1 } else { 0 })

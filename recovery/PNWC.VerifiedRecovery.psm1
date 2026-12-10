#Requires -Version 5.1
# Ordinary readable-file recovery only. This module does not elevate, change ACLs,
# invoke drive tools, follow links, decrypt EFS, or replace destination files.
Set-StrictMode -Version 2.0

function Resolve-RecoveryPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ($Path -notmatch '^[A-Za-z]:[\\/]' -or $Path -match '[*?]' -or $Path.Substring(2).Contains(':')) {
        throw 'Use an absolute local filesystem path without wildcards, device namespaces or alternate streams.'
    }
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    if ($full.Length -eq 2) { $full += '\' }
    foreach ($segment in $full.Substring(3).Split('\')) {
        if ($segment -match '[. ]$|^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)') {
            throw "Ambiguous or reserved path component: $segment"
        }
    }
    # GetFullPath/Get-Item.Name can retain 8.3 names, especially aliases of
    # newly created directories. Fail closed instead of trusting a lexical
    # boundary comparison between a short spelling and a long spelling.
    if ($full -match '~[0-9]') {
        throw 'Short path aliases are unsupported; use the full long spelling without a tilde followed by a digit.'
    }
    return $full
}

function Test-RecoveryWithin {
    param([string]$Path, [string]$Parent)
    return $Path.Equals($Parent, [StringComparison]::OrdinalIgnoreCase) -or
        $Path.StartsWith($Parent.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Assert-RecoveryOrdinaryPath {
    param([string]$Path)
    $current = $Path
    while ($current) {
        # GetAttributes reports dangling links too; Exists would miss them.
        try { $attributes = [IO.File]::GetAttributes($current) }
        catch {
            $cause = $_.Exception
            while ($cause.InnerException) { $cause = $cause.InnerException }
            if ($cause -isnot [IO.FileNotFoundException] -and $cause -isnot [IO.DirectoryNotFoundException]) { throw }
            $attributes = $null
        }
        if ($null -ne $attributes -and ($attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Reparse points are not supported: $current"
        }
        if ($null -ne $attributes -and ($attributes -band [IO.FileAttributes]::Encrypted)) {
            throw "EFS-encrypted items are not supported: $current"
        }
        $parent = [IO.Directory]::GetParent($current)
        if ($null -eq $parent) { break }
        $current = $parent.FullName
    }
}

function Get-RecoveryHash {
    param([string]$Path)
    Assert-RecoveryOrdinaryPath $Path
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $length = $stream.Length
        $hash = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
        return [pscustomobject]@{ Length = $length; Sha256 = $hash }
    } finally { $sha.Dispose(); $stream.Dispose() }
}

function Get-RecoveryDirectoryEntries {
    # Materialized per directory so enumeration failures surface in one place.
    param([string]$Path)
    return @([IO.Directory]::EnumerateFileSystemEntries($Path))
}

function Get-RecoveryInnermostException {
    param($ErrorRecord)
    $cause = $ErrorRecord.Exception
    while ($cause.InnerException) { $cause = $cause.InnerException }
    return $cause
}

function Test-RecoveryReadFailure {
    # Only ordinary I/O and access failures may be recorded. Anything else,
    # including a reparse/EFS refusal raised by a concurrent change, still stops.
    param($ErrorRecord)
    $cause = Get-RecoveryInnermostException $ErrorRecord
    return ($cause -is [IO.IOException] -or $cause -is [UnauthorizedAccessException]) -and
        $cause -isnot [IO.FileNotFoundException] -and $cause -isnot [IO.DirectoryNotFoundException]
}

function Get-RecoveryInventory {
    param([string]$Root, [int]$MaxFiles, [int]$MaxDepth, [switch]$RecordUnsupported)
    $files = New-Object 'System.Collections.Generic.List[object]'
    $directories = New-Object 'System.Collections.Generic.List[string]'
    $excluded = New-Object 'System.Collections.Generic.List[object]'
    $pending = New-Object 'System.Collections.Generic.Stack[object]'
    $pending.Push([pscustomobject]@{ Path = $Root; Depth = 0; Relative = '' })
    while ($pending.Count -gt 0) {
        $next = $pending.Pop()
        Assert-RecoveryOrdinaryPath $next.Path
        if ($RecordUnsupported -and $next.Depth -gt 0) {
            try { $entries = Get-RecoveryDirectoryEntries $next.Path }
            catch {
                if (-not (Test-RecoveryReadFailure $_)) { throw }
                # The directory itself is still created; its contents are not claimed.
                $excluded.Add([pscustomobject][ordered]@{ RelativePath = $next.Relative; Reason = 'UnreadableDirectory' })
                if (($files.Count + $excluded.Count) -gt $MaxFiles) { throw 'MaxFiles reached; recovery inventory is incomplete.' }
                continue
            }
        } else { $entries = Get-RecoveryDirectoryEntries $next.Path }
        foreach ($rawEntry in $entries) {
            $rootLength = $Root.TrimEnd('\').Length + 1
            if ($RecordUnsupported) {
                try { $entry = Resolve-RecoveryPath $rawEntry }
                catch {
                    $excluded.Add([pscustomobject][ordered]@{ RelativePath = $rawEntry.Substring($rootLength); Reason = 'UnsupportedName' })
                    if (($files.Count + $excluded.Count) -gt $MaxFiles) { throw 'MaxFiles reached; recovery inventory is incomplete.' }
                    continue
                }
            } else {
                $entry = Resolve-RecoveryPath $rawEntry
                Assert-RecoveryOrdinaryPath $entry
            }
            $relative = $entry.Substring($rootLength)
            if ($relative.Split('\')[0] -ieq '.pnwc-recovery') { throw 'The source uses the reserved .pnwc-recovery name.' }
            if ($RecordUnsupported) {
                # Excluded entries are recorded, never followed, decrypted or copied.
                $attributes = [IO.File]::GetAttributes($entry)
                $reason = $null
                if ($attributes -band [IO.FileAttributes]::ReparsePoint) { $reason = 'ReparsePoint' }
                elseif ($attributes -band [IO.FileAttributes]::Encrypted) { $reason = 'Encrypted' }
                if ($reason) {
                    $excluded.Add([pscustomobject][ordered]@{ RelativePath = $relative; Reason = $reason })
                    if (($files.Count + $excluded.Count) -gt $MaxFiles) { throw 'MaxFiles reached; recovery inventory is incomplete.' }
                    continue
                }
            } else {
                $attributes = [IO.File]::GetAttributes($entry)
            }
            if ($attributes -band [IO.FileAttributes]::Directory) {
                if ($next.Depth -ge $MaxDepth) { throw "MaxDepth reached; recovery inventory is incomplete: $entry" }
                $directories.Add($relative)
                if ($directories.Count -gt $MaxFiles) { throw 'Directory inventory limit reached; recovery is incomplete.' }
                $pending.Push([pscustomobject]@{ Path = $entry; Depth = ($next.Depth + 1); Relative = $relative })
            } else {
                if (($files.Count + $excluded.Count) -ge $MaxFiles) { throw 'MaxFiles reached; recovery inventory is incomplete.' }
                if ($RecordUnsupported) {
                    try { $hash = Get-RecoveryHash $entry }
                    catch {
                        if (-not (Test-RecoveryReadFailure $_)) { throw }
                        $excluded.Add([pscustomobject][ordered]@{ RelativePath = $relative; Reason = 'Unreadable' })
                        continue
                    }
                } else { $hash = Get-RecoveryHash $entry }
                $files.Add([pscustomobject]@{ RelativePath = $relative; Length = $hash.Length; Sha256 = $hash.Sha256 })
            }
        }
    }
    $inventory = [pscustomobject]@{
        Files = @($files.ToArray() | Sort-Object RelativePath)
        Directories = @($directories.ToArray() | Sort-Object)
    }
    # Default-mode inventories keep their original shape so earlier manifests
    # still compare byte-for-byte on resume.
    if ($RecordUnsupported) {
        $inventory | Add-Member -NotePropertyName Excluded -NotePropertyValue @($excluded.ToArray() | Sort-Object RelativePath, Reason)
    }
    return $inventory
}

function Write-RecoveryNewJson {
    param([string]$Path, $Value)
    Assert-RecoveryOrdinaryPath $Path
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes(($Value | ConvertTo-Json -Depth 12))
    $stream = [IO.File]::Open($Path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) }
    finally { $stream.Dispose() }
}

function Assert-RecoveryDestinationInventory {
    param([string]$Destination, $Inventory)
    $expected = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $Inventory.Files) { $expected.Add($file.RelativePath, 'File') }
    foreach ($directory in $Inventory.Directories) { $expected.Add($directory, 'Directory') }
    $pending = New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($Destination)
    while ($pending.Count -gt 0) {
        $next = $pending.Pop()
        Assert-RecoveryOrdinaryPath $next
        foreach ($entry in [IO.Directory]::EnumerateFileSystemEntries($next)) {
            Assert-RecoveryOrdinaryPath $entry
            $relative = $entry.Substring($Destination.TrimEnd('\').Length + 1)
            if ($relative -ieq '.pnwc-recovery') { continue }
            if (-not $expected.ContainsKey($relative)) { throw "Unexpected existing destination item: $relative" }
            $isDirectory = [bool]([IO.File]::GetAttributes($entry) -band [IO.FileAttributes]::Directory)
            if ($isDirectory -ne ($expected[$relative] -eq 'Directory')) { throw "Destination type collision: $relative" }
            if ($isDirectory) { $pending.Push($entry) }
        }
    }
}

function Invoke-PnwcVerifiedRecovery {
    <#
    .SYNOPSIS
        Copies readable ordinary files with SHA-256 verification and explicit resume.
    .DESCRIPTION
        Starts only in a new/empty dedicated destination. Resume requires its
        immutable source inventory, then rehashes source and every existing copy.
        A conflicting file stops the run. Data writes use CreateNew staging and
        a no-overwrite File.Move; partial stages remain as evidence, never reused.
        File-level resume retries incomplete files from byte zero. No ACL bypass,
        EFS decryption, ADS, hard-link identity, security or timestamp preservation.
        -RecordUnsupported records (never follows, decrypts or copies) links,
        EFS items, unreadable files/directories and unsupported names inside the
        source, recovers the rest and reports Partial (exit 10). Without it,
        any such item still fails the whole run.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination,
        [switch]$Resume,
        [ValidateRange(1, 1000000)][int]$MaxFiles = 100000,
        [ValidateRange(0, 256)][int]$MaxDepth = 64,
        [string]$CaseRoot,
        [string]$CaseId,
        [switch]$RecordUnsupported
    )
    # WhatIf deliberately exits before validation, enumeration or artefacts.
    if (-not $PSCmdlet.ShouldProcess($Destination, 'Recover readable files with content verification; never overwrite')) { return }
    $sourcePath = Resolve-RecoveryPath $Source
    $destinationPath = Resolve-RecoveryPath $Destination
    if ((Test-RecoveryWithin $sourcePath $destinationPath) -or (Test-RecoveryWithin $destinationPath $sourcePath)) {
        throw 'Source and destination must be separate, non-overlapping directories.'
    }
    if ($destinationPath.Length -le 3) { throw 'Destination must be a dedicated subdirectory, not a volume root.' }
    Assert-RecoveryOrdinaryPath $sourcePath
    Assert-RecoveryOrdinaryPath $destinationPath
    if (-not [IO.Directory]::Exists($sourcePath)) { throw 'Source must be an existing readable directory.' }
    if ([IO.File]::Exists($destinationPath)) { throw 'Destination is an existing file.' }
    $case = $null
    if ([bool]$CaseRoot -ne [bool]$CaseId) { throw 'Supply CaseRoot and CaseId together.' }
    if ($CaseRoot) {
        $casePath = Resolve-RecoveryPath $CaseRoot
        if ((Test-RecoveryWithin $casePath $sourcePath) -or (Test-RecoveryWithin $casePath $destinationPath) -or
            (Test-RecoveryWithin $sourcePath $casePath)) {
            throw 'CaseRoot must be outside the source tree and cannot be inside the destination tree.'
        }
        Assert-RecoveryOrdinaryPath $casePath
        Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'toolkit\PNWC.Toolkit.psm1') -ErrorAction Stop
        $case = Initialize-PnwcCase -CaseRoot $casePath -CaseId $CaseId
        if ((Test-RecoveryWithin $destinationPath $casePath) -and
            ($destinationPath.Equals($case.RecoveryDirectory, [StringComparison]::OrdinalIgnoreCase) -or
            -not (Test-RecoveryWithin $destinationPath $case.RecoveryDirectory))) {
            throw 'An in-case destination must be a dedicated subdirectory strictly below this case Recovery directory.'
        }
    }
    $lock = $null
    try {
        $expectedMode = if ($RecordUnsupported) { 'Record' } else { 'Fail' }
        if ($Resume) {
            # Report a mode mismatch before a default-mode scan fails on an item
            # the first run recorded. Read-only; the full checks follow below.
            $earlyManifest = Join-Path (Join-Path $destinationPath '.pnwc-recovery') 'manifest.json'
            Assert-RecoveryOrdinaryPath $earlyManifest
            if ([IO.File]::Exists($earlyManifest)) {
                $peek = [IO.File]::ReadAllText($earlyManifest) | ConvertFrom-Json -ErrorAction Stop
                $peekMode = if ($peek.PSObject.Properties['UnsupportedItems']) { [string]$peek.UnsupportedItems } else { 'Fail' }
                if ($peekMode -cne $expectedMode) { throw 'Recovery manifest mode does not match; resume with the same -RecordUnsupported setting as the first run.' }
            }
        }
        # Hash everything before creating a destination. Failure is never a
        # partial-success scan, including unreadable, linked or EFS source data.
        $inventory = Get-RecoveryInventory $sourcePath $MaxFiles $MaxDepth -RecordUnsupported:$RecordUnsupported
        $stateDirectory = Join-Path $destinationPath '.pnwc-recovery'
        $manifestPath = Join-Path $stateDirectory 'manifest.json'
        if ($Resume) {
            Assert-RecoveryOrdinaryPath $stateDirectory
            Assert-RecoveryOrdinaryPath $manifestPath
            if (-not [IO.File]::Exists($manifestPath)) { throw 'Resume requires an existing recovery manifest.' }
        } else {
            if ([IO.Directory]::Exists($destinationPath)) {
                $existing = [IO.Directory]::EnumerateFileSystemEntries($destinationPath).GetEnumerator()
                try { if ($existing.MoveNext()) { throw 'Start requires an empty destination; use Resume only for a prior verified-recovery run.' } }
                finally { if ($existing -is [IDisposable]) { $existing.Dispose() } }
            }
            Assert-RecoveryOrdinaryPath $destinationPath
            [void][IO.Directory]::CreateDirectory($stateDirectory)
        }
        # Lock is retained, never deleted/replaced: a cooperating invocation
        # cannot slip between closing and deleting the lock pathname.
        $lockPath = Join-Path $stateDirectory 'session.lock'
        Assert-RecoveryOrdinaryPath $lockPath
        $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        if ($Resume) {
            $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json -ErrorAction Stop
            if ($manifest.SchemaVersion -ne 'pnwc-recovery/1' -or $manifest.Source -ine $sourcePath -or
                $manifest.Destination -ine $destinationPath) { throw 'Recovery manifest identity does not match this invocation.' }
            $manifestMode = if ($manifest.PSObject.Properties['UnsupportedItems']) { [string]$manifest.UnsupportedItems } else { 'Fail' }
            if ($manifestMode -cne $expectedMode) {
                throw 'Recovery manifest mode does not match; resume with the same -RecordUnsupported setting as the first run.'
            }
            # Do not use manifest paths for writes. Compare the complete current
            # inventory first, then use only paths produced by our own scanner.
            $pinned = $manifest.Inventory | ConvertTo-Json -Depth 10 -Compress
            $current = $inventory | ConvertTo-Json -Depth 10 -Compress
            if ($pinned -cne $current) { throw 'Source inventory/content changed since the first run; keep this destination and start a new recovery.' }
        } else {
            $manifest = [ordered]@{
                SchemaVersion = 'pnwc-recovery/1'; ToolVersion = '1.1.0'
                CreatedUtc = [DateTime]::UtcNow.ToString('o'); Source = $sourcePath; Destination = $destinationPath
                Inventory = $inventory
            }
            if ($RecordUnsupported) { $manifest.UnsupportedItems = 'Record' }
            Write-RecoveryNewJson $manifestPath $manifest
        }
        Assert-RecoveryDestinationInventory $destinationPath $inventory
        $stagingDirectory = Join-Path $stateDirectory 'staging'
        Assert-RecoveryOrdinaryPath $stagingDirectory
        [void][IO.Directory]::CreateDirectory($stagingDirectory)
        # Validate ALL existing copies before adding any recovered file.
        $verified = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($file in $inventory.Files) {
            $target = Join-Path $destinationPath $file.RelativePath
            Assert-RecoveryOrdinaryPath $target
            if ([IO.File]::Exists($target)) {
                $hash = Get-RecoveryHash $target
                if ($hash.Length -ne $file.Length -or $hash.Sha256 -cne $file.Sha256) { throw "Destination content conflict; nothing will be overwritten: $($file.RelativePath)" }
                [void]$verified.Add($file.RelativePath)
            }
        }
        foreach ($directory in $inventory.Directories) {
            $targetDirectory = Join-Path $destinationPath $directory
            Assert-RecoveryOrdinaryPath $targetDirectory
            [void][IO.Directory]::CreateDirectory($targetDirectory)
        }
        $copied = 0
        foreach ($file in $inventory.Files) {
            if ($verified.Contains($file.RelativePath)) { continue }
            $sourceFile = Join-Path $sourcePath $file.RelativePath
            $target = Join-Path $destinationPath $file.RelativePath
            Assert-RecoveryOrdinaryPath $sourceFile
            Assert-RecoveryOrdinaryPath $target
            Assert-RecoveryOrdinaryPath $stagingDirectory
            $stage = Join-Path $stagingDirectory ([guid]::NewGuid().ToString('N') + '.partial')
            $inputStream = $null
            $outputStream = $null
            try {
                $inputStream = [IO.File]::Open($sourceFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
                $outputStream = [IO.File]::Open($stage, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                $inputStream.CopyTo($outputStream, 1048576)
                $outputStream.Flush($true)
            } finally {
                if ($outputStream) { $outputStream.Dispose() }
                if ($inputStream) { $inputStream.Dispose() }
            }
            $hash = Get-RecoveryHash $stage
            if ($hash.Length -ne $file.Length -or $hash.Sha256 -cne $file.Sha256) { throw "Copied content differs from pinned source; stage retained: $($file.RelativePath)" }
            Assert-RecoveryOrdinaryPath $target
            # .NET Framework two-argument Move refuses an existing target.
            # Staging is in this same destination tree to keep commit on-volume.
            [IO.File]::Move($stage, $target)
            $committedHash = Get-RecoveryHash $target
            if ($committedHash.Length -ne $file.Length -or $committedHash.Sha256 -cne $file.Sha256) { throw "Post-commit content verification failed: $($file.RelativePath)" }
            $copied++
        }
        # A source mutation during copying is a failure even if copies match
        # the initial inventory. This is a snapshot check, not a live backup.
        $finalInventory = Get-RecoveryInventory $sourcePath $MaxFiles $MaxDepth -RecordUnsupported:$RecordUnsupported
        if (($inventory | ConvertTo-Json -Depth 10 -Compress) -cne ($finalInventory | ConvertTo-Json -Depth 10 -Compress)) {
            throw 'Source changed during recovery; retained copies are not a complete current snapshot.'
        }
        $excludedItems = @(if ($RecordUnsupported) { $inventory.Excluded })
        $byReason = [ordered]@{}
        foreach ($item in $excludedItems) { $byReason[[string]$item.Reason] = 1 + $(if ($byReason.Contains([string]$item.Reason)) { $byReason[[string]$item.Reason] } else { 0 }) }
        $partial = $excludedItems.Count -gt 0
        $result = [pscustomobject]@{
            SchemaVersion = 'pnwc-recovery/1'; ToolVersion = '1.1.0'
            Status = $(if ($partial) { 'Partial' } else { 'Succeeded' }); ExitCode = $(if ($partial) { 10 } else { 0 })
            Source = $sourcePath; Destination = $destinationPath; ManifestPath = $manifestPath
            Files = $inventory.Files.Count; Copied = $copied; VerifiedExisting = $verified.Count
            Verification = 'SHA256'; Scope = 'Ordinary readable file unnamed data streams only'
            UnsupportedItems = $(if ($RecordUnsupported) { 'Record' } else { 'Fail' })
            Excluded = $excludedItems.Count; ExcludedByReason = [pscustomobject]$byReason
            # The complete list is in the manifest; keep case envelopes bounded.
            ExcludedSample = @($excludedItems | Select-Object -First 200)
        }
        $receipt = Join-Path $stateDirectory ('result-' + [guid]::NewGuid().ToString('N') + '.json')
        Write-RecoveryNewJson $receipt $result
        if ($case) {
            $summary = if ($partial) { "SHA-256 verified $($result.Files) readable files; $($result.Excluded) unsupported or unreadable items recorded and NOT recovered (see manifest)." } else { "SHA-256 verified $($result.Files) readable files." }
            Write-PnwcStageResult -CaseDirectory $case.CaseDirectory -Tool 'Fix-DriveAccess.VerifiedRecovery' -ToolVersion '1.1.0' -Status $result.Status -Summary $summary -Details $result -NativeExitCode $result.ExitCode | Out-Null
        }
        return $result
    } catch {
        if ($case) {
            Write-PnwcStageResult -CaseDirectory $case.CaseDirectory -Tool 'Fix-DriveAccess.VerifiedRecovery' -ToolVersion '1.1.0' -Status Failed -Summary $_.Exception.Message -NativeExitCode 20 | Out-Null
        }
        throw
    } finally { if ($lock) { $lock.Dispose() } }
}

Export-ModuleMember -Function Invoke-PnwcVerifiedRecovery

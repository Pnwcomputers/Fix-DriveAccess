#Requires -Version 5.1
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$failures = New-Object 'System.Collections.Generic.List[string]'
$checks = 0
$repo = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $repo 'recovery\PNWC.VerifiedRecovery.psm1') -Force
$module = Get-Module PNWC.VerifiedRecovery
$tempRoot = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'
$fixture = Join-Path $tempRoot ('PNWC_VerifiedRecovery_' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw $Message } }
function Assert-Throws {
    param([scriptblock]$Body, [string]$Pattern)
    $failure = $null
    try { & $Body | Out-Null } catch { $failure = $_ }
    Assert-True ($null -ne $failure) 'Expected a failure.'
    if ($Pattern) { Assert-True ($failure.Exception.Message -match $Pattern) "Wrong failure: $failure" }
}
function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    $script:checks++
    try { & $Body; Write-Host "PASS $Name" }
    catch { $script:failures.Add("${Name}: $($_.Exception.Message)"); Write-Host "FAIL ${Name}: $_" }
}
function New-Fixture {
    $root = Join-Path $fixture ([guid]::NewGuid().ToString('N'))
    $source = Join-Path $root 'source'
    [void][IO.Directory]::CreateDirectory((Join-Path $source 'empty'))
    [void][IO.Directory]::CreateDirectory((Join-Path $source 'nested'))
    [IO.File]::WriteAllText((Join-Path $source 'a.txt'), 'same byte count A')
    [IO.File]::WriteAllText((Join-Path $source 'nested\b.txt'), 'ordinary file B')
    [IO.File]::WriteAllBytes((Join-Path $source 'zero.bin'), [byte[]]@())
    return [pscustomobject]@{ Source = $source; Destination = (Join-Path $root 'recovered'); Root = $root }
}

try {
    Test-Case 'Production recovery files parse on this PowerShell host' {
        foreach ($path in @('Invoke-VerifiedRecovery.ps1', 'recovery\PNWC.VerifiedRecovery.psm1')) {
            $tokens = $null; $errors = $null
            [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $repo $path), [ref]$tokens, [ref]$errors)
            Assert-True ($errors.Count -eq 0) ($errors | Out-String)
        }
    }
    Test-Case 'Copies nested and empty files, preserves empty directories and verifies contents' {
        $f = New-Fixture
        $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination
        Assert-True ($result.Files -eq 3 -and $result.Copied -eq 3 -and $result.VerifiedExisting -eq 0) 'Incorrect result counts.'
        Assert-True ([IO.Directory]::Exists((Join-Path $f.Destination 'empty'))) 'Empty directory missing.'
        foreach ($relative in @('a.txt', 'nested\b.txt', 'zero.bin')) {
            Assert-True ((Get-FileHash -LiteralPath (Join-Path $f.Source $relative)).Hash -eq (Get-FileHash -LiteralPath (Join-Path $f.Destination $relative)).Hash) 'Content mismatch.'
        }
    }
    Test-Case 'A complete resume rehashes existing files and does not replace them' {
        $f = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination | Out-Null
        $stamp = [DateTime]::UtcNow.AddYears(-1)
        [IO.File]::SetLastWriteTimeUtc((Join-Path $f.Destination 'a.txt'), $stamp)
        $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume
        Assert-True ($result.Copied -eq 0 -and $result.VerifiedExisting -eq 3) 'Resume copied an existing file.'
        Assert-True ([IO.File]::GetLastWriteTimeUtc((Join-Path $f.Destination 'a.txt')) -eq $stamp) 'Existing file was replaced.'
    }
    Test-Case 'An interrupted staged file is retained and resumed from byte zero' {
        $f = New-Fixture
        # Inject one failure after a real stage has been written. No production
        # failure switch exists. The test replaces only the private hash helper.
        $originalHash = & $module { (Get-Command Get-RecoveryHash).ScriptBlock }
        try {
            & $module {
                $script:RecoveryOriginalHash = (Get-Command Get-RecoveryHash).ScriptBlock
                function script:Get-RecoveryHash {
                    param([string]$Path)
                    if ($Path.EndsWith('.partial')) { throw 'Simulated interruption after staged copy.' }
                    & $script:RecoveryOriginalHash $Path
                }
            }
            Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination } 'Simulated interruption'
        } finally { & $module { param($Body) Set-Item Function:script:Get-RecoveryHash $Body } $originalHash }
        $partial = @(Get-ChildItem -LiteralPath (Join-Path $f.Destination '.pnwc-recovery\staging') -File)
        Assert-True ($partial.Count -eq 1) 'Interrupted stage was not retained.'
        $partialHash = (Get-FileHash -LiteralPath $partial[0].FullName).Hash
        $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume
        Assert-True ($result.Copied -eq 3) 'Resume did not recover missing files.'
        Assert-True ((Get-FileHash -LiteralPath $partial[0].FullName).Hash -eq $partialHash) 'Prior stage was replaced.'
    }
    Test-Case 'Same-size same-time destination corruption is a conflict, never an overwrite' {
        $f = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination | Out-Null
        $target = Join-Path $f.Destination 'a.txt'
        $stamp = [IO.File]::GetLastWriteTimeUtc($target)
        [IO.File]::WriteAllText($target, 'same byte count B')
        [IO.File]::SetLastWriteTimeUtc($target, $stamp)
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume } 'content conflict'
        Assert-True ([IO.File]::ReadAllText($target) -eq 'same byte count B') 'Conflicting file was overwritten.'
    }
    Test-Case 'Changed source content refuses resume even with unchanged length and time' {
        $f = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination | Out-Null
        $sourceFile = Join-Path $f.Source 'a.txt'
        $stamp = [IO.File]::GetLastWriteTimeUtc($sourceFile)
        [IO.File]::WriteAllText($sourceFile, 'same byte count B')
        [IO.File]::SetLastWriteTimeUtc($sourceFile, $stamp)
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume } 'Source inventory/content changed'
        Assert-True ([IO.File]::ReadAllText((Join-Path $f.Destination 'a.txt')) -eq 'same byte count A') 'Recovered original was changed.'
    }
    Test-Case 'Added source files refuse resume' {
        $f = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Source 'new.txt'), 'new')
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume } 'Source inventory/content changed'
    }
    Test-Case 'Populated fresh destination and unrecognized resume destinations fail closed' {
        $f = New-Fixture
        [void][IO.Directory]::CreateDirectory($f.Destination)
        [IO.File]::WriteAllText((Join-Path $f.Destination 'existing.txt'), 'preserve')
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination } 'empty destination'
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume } 'existing recovery manifest'
        Assert-True ([IO.File]::ReadAllText((Join-Path $f.Destination 'existing.txt')) -eq 'preserve') 'Existing data changed.'
    }
    Test-Case 'Unexpected destination files refuse resume before copying' {
        $f = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination | Out-Null
        [IO.File]::WriteAllText((Join-Path $f.Destination 'foreign.txt'), 'preserve')
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume } 'Unexpected existing destination'
    }
    Test-Case 'Source and destination overlap is rejected in both directions' {
        $f = New-Fixture
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination (Join-Path $f.Source 'copy') } 'non-overlapping'
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Root } 'non-overlapping'
    }
    Test-Case 'WhatIf creates no destination or case artefacts and does not validate input' {
        $f = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source 'not a real source' -Destination $f.Destination -CaseRoot (Join-Path $f.Root 'cases') -CaseId 'CASE-1' -WhatIf
        Assert-True (-not [IO.Directory]::Exists($f.Destination)) 'WhatIf created a destination.'
        Assert-True (-not [IO.Directory]::Exists((Join-Path $f.Root 'cases'))) 'WhatIf created a case.'
    }
    Test-Case 'Inventory limits fail before destination creation, never report partial success' {
        $f = New-Fixture
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -MaxFiles 1 } 'limit|MaxFiles'
        Assert-True (-not [IO.Directory]::Exists($f.Destination)) 'Limit failure created destination.'
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -MaxDepth 0 } 'MaxDepth'
    }
    Test-Case 'Source reparse points fail before destination creation' {
        $f = New-Fixture
        New-Item -ItemType Junction -Path (Join-Path $f.Source 'link') -Target (Join-Path $f.Source 'nested') | Out-Null
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination } 'Reparse points'
        Assert-True (-not [IO.Directory]::Exists($f.Destination)) 'Link failure created destination.'
    }
    Test-Case 'Destination ancestor junctions and source namespace aliases are rejected' {
        $f = New-Fixture
        $real = Join-Path $f.Root 'real'
        [void][IO.Directory]::CreateDirectory($real)
        New-Item -ItemType Junction -Path (Join-Path $f.Root 'alias') -Target $real | Out-Null
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination (Join-Path $f.Root 'alias\copy') } 'Reparse points'
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source ('\\?\' + $f.Source) -Destination $f.Destination } 'absolute local'
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source ($f.Source + ':stream') -Destination $f.Destination } 'absolute local'
    }
    Test-Case 'Manifest tampering never supplies write paths' {
        $f = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination | Out-Null
        $manifestPath = Join-Path $f.Destination '.pnwc-recovery\manifest.json'
        $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
        $manifest.Inventory.Files[0].RelativePath = '..\outside.txt'
        [IO.File]::WriteAllText($manifestPath, ($manifest | ConvertTo-Json -Depth 12))
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume } 'Source inventory/content changed'
        Assert-True (-not [IO.File]::Exists((Join-Path $f.Root 'outside.txt'))) 'Tampered path was used.'
    }
    Test-Case 'Cooperating recovery sessions cannot acquire the same lock' {
        $f = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination | Out-Null
        $lock = [IO.File]::Open((Join-Path $f.Destination '.pnwc-recovery\session.lock'), [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try { Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume } 'another process|being used' }
        finally { $lock.Dispose() }
    }
    Test-Case 'A destination appearing after staging is preserved by the commit operation' {
        $f = New-Fixture
        $originalHash = & $module { (Get-Command Get-RecoveryHash).ScriptBlock }
        try {
            & $module {
                param($Destination)
                $script:RecoveryOriginalHash = (Get-Command Get-RecoveryHash).ScriptBlock
                $script:RaceTarget = Join-Path $Destination 'a.txt'
                function script:Get-RecoveryHash {
                    param([string]$Path)
                    $result = & $script:RecoveryOriginalHash $Path
                    if ($Path.EndsWith('.partial')) { [IO.File]::WriteAllText($script:RaceTarget, 'concurrent writer') }
                    return $result
                }
            } $f.Destination
            Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination } 'already exists'
        } finally { & $module { param($Body) Set-Item Function:script:Get-RecoveryHash $Body } $originalHash }
        Assert-True ([IO.File]::ReadAllText((Join-Path $f.Destination 'a.txt')) -eq 'concurrent writer') 'Concurrent destination was overwritten.'
    }
    Test-Case 'CaseRoot cannot write into the source or destination tree' {
        $f = New-Fixture
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -CaseRoot (Join-Path $f.Source 'cases') -CaseId CASE-1 } 'outside the source tree'
        Assert-True (-not [IO.Directory]::Exists((Join-Path $f.Source 'cases'))) 'Case wrote into source.'
    }
    Test-Case 'Short ancestor aliases cannot conceal recovery tree overlap' {
        $f = New-Fixture
        $fileSystem = New-Object -ComObject Scripting.FileSystemObject
        try { $short = $fileSystem.GetFolder($f.Source).ShortPath }
        finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($fileSystem) }
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination (Join-Path $short 'copy') } 'Short path aliases|non-overlapping'
    }
    Test-Case 'Case envelopes record real recovery success and a later resume conflict' {
        $f = New-Fixture
        $caseRoot = Join-Path $f.Root 'cases'
        # Cases must be siblings of both trees, as intended on the bench.
        $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -CaseRoot $caseRoot -CaseId 'CASE-101'
        $casePath = Join-Path $caseRoot 'CASE-101'
        $stages = @(Get-ChildItem -LiteralPath (Join-Path $casePath 'Results') -Filter '*.json' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json })
        Assert-True ($stages.Count -eq 1 -and $stages[0].status -eq 'Succeeded' -and $stages[0].exitCode -eq 0 -and $stages[0].nativeExitCode -eq 0) 'Missing successful recovery envelope.'
        Assert-True ($stages[0].details.Verification -eq 'SHA256' -and $result.Files -eq 3) 'Envelope lost recovery verification.'
        [IO.File]::WriteAllText((Join-Path $f.Destination 'a.txt'), 'conflict')
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -CaseRoot $caseRoot -CaseId 'CASE-101' -Resume } 'content conflict'
        $stages = @(Get-ChildItem -LiteralPath (Join-Path $casePath 'Results') -Filter '*.json' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json })
        $failed = @($stages | Where-Object { $_.status -eq 'Failed' -and $_.exitCode -eq 20 -and $_.nativeExitCode -eq 20 })
        Assert-True ($stages.Count -eq 2 -and $failed.Count -eq 1) 'Resume conflict was not recorded as failure.'
        Import-Module (Join-Path $repo 'toolkit\PNWC.Toolkit.psm1') -Force
        $report = Export-PnwcCaseReport -CaseDirectory $casePath
        Assert-True ([IO.File]::ReadAllText($report.Html).Contains('Fix-DriveAccess.VerifiedRecovery')) 'Unified report lacks recovery stage.'
    }
    Test-Case 'A dedicated subdirectory of the selected case Recovery directory is supported' {
        $f = New-Fixture
        $caseRoot = Join-Path $f.Root 'cases'
        $inCaseDestination = Join-Path $caseRoot 'CASE-102\Recovery\readable-files'
        $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $inCaseDestination -CaseRoot $caseRoot -CaseId 'CASE-102'
        Assert-True ($result.Files -eq 3 -and [IO.File]::Exists((Join-Path $inCaseDestination 'a.txt'))) 'In-case recovery failed.'
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination (Join-Path $caseRoot 'CASE-102\Recovery') -CaseRoot $caseRoot -CaseId 'CASE-102' } 'strictly below'
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination (Join-Path $caseRoot 'OTHER\Recovery\copy') -CaseRoot $caseRoot -CaseId 'CASE-102' } 'strictly below'
    }
    Test-Case 'RecordUnsupported records a source junction without following it and reports Partial' {
        $f = New-Fixture
        New-Item -ItemType Junction -Path (Join-Path $f.Source 'link') -Target (Join-Path $f.Source 'nested') | Out-Null
        $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -RecordUnsupported
        Assert-True ($result.Status -eq 'Partial' -and $result.ExitCode -eq 10 -and $result.Excluded -eq 1) 'Junction was not recorded as a partial outcome.'
        Assert-True ($result.ExcludedSample[0].RelativePath -eq 'link' -and $result.ExcludedSample[0].Reason -eq 'ReparsePoint') 'Wrong exclusion record.'
        Assert-True ($result.Files -eq 3 -and $result.Copied -eq 3) 'Ordinary files were not all recovered.'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $f.Destination 'link'))) 'Excluded junction was materialized in the destination.'
        $manifest = [IO.File]::ReadAllText((Join-Path $f.Destination '.pnwc-recovery\manifest.json')) | ConvertFrom-Json
        Assert-True ($manifest.UnsupportedItems -eq 'Record' -and @($manifest.Inventory.Excluded).Count -eq 1) 'Manifest lacks the pinned exclusion list.'
        $again = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume -RecordUnsupported
        Assert-True ($again.Copied -eq 0 -and $again.VerifiedExisting -eq 3 -and $again.ExitCode -eq 10) 'Record-mode resume did not verify existing copies.'
    }
    Test-Case 'Default mode still refuses the same junction, and resume mode must match the first run' {
        $f = New-Fixture
        New-Item -ItemType Junction -Path (Join-Path $f.Source 'link') -Target (Join-Path $f.Source 'nested') | Out-Null
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination } 'Reparse points'
        Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -RecordUnsupported | Out-Null
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume } 'mode does not match'
        $g = New-Fixture
        Invoke-PnwcVerifiedRecovery -Source $g.Source -Destination $g.Destination | Out-Null
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $g.Source -Destination $g.Destination -Resume -RecordUnsupported } 'mode does not match'
    }
    Test-Case 'A clean source in record mode succeeds with an empty exclusion list' {
        $f = New-Fixture
        $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -RecordUnsupported
        Assert-True ($result.Status -eq 'Succeeded' -and $result.ExitCode -eq 0 -and $result.Excluded -eq 0) 'Clean record-mode run was not a success.'
        $again = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume -RecordUnsupported
        Assert-True ($again.VerifiedExisting -eq 3) 'Empty exclusion list did not survive a manifest round trip.'
    }
    Test-Case 'A file locked by another handle is recorded as Unreadable; releasing it refuses resume' {
        $f = New-Fixture
        $locked = Join-Path $f.Source 'nested\locked.txt'
        [IO.File]::WriteAllText($locked, 'held open without sharing')
        $handle = [IO.File]::Open($locked, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
        try {
            Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination (Join-Path $f.Root 'default') } 'another process|being used'
            $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -RecordUnsupported
        } finally { $handle.Dispose() }
        Assert-True ($result.ExitCode -eq 10 -and $result.ExcludedByReason.Unreadable -eq 1 -and $result.ExcludedSample[0].RelativePath -eq 'nested\locked.txt') 'Locked file was not recorded as unreadable.'
        Assert-True (-not [IO.File]::Exists((Join-Path $f.Destination 'nested\locked.txt'))) 'Unreadable file appeared in the destination.'
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -Resume -RecordUnsupported } 'Source inventory/content changed'
    }
    Test-Case 'Unreadable subdirectories and unsupported names are recorded; other failures still stop' {
        $f = New-Fixture
        [IO.File]::WriteAllText((Join-Path $f.Source 'Report~1.txt'), 'tilde-digit name')
        $originalEntries = & $module { (Get-Command Get-RecoveryDirectoryEntries).ScriptBlock }
        try {
            & $module {
                $script:RecoveryOriginalEntries = (Get-Command Get-RecoveryDirectoryEntries).ScriptBlock
                function script:Get-RecoveryDirectoryEntries {
                    param([string]$Path)
                    if ($Path.EndsWith('\nested')) { throw (New-Object UnauthorizedAccessException 'Simulated access denied.') }
                    & $script:RecoveryOriginalEntries $Path
                }
            }
            $result = Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -RecordUnsupported
            Assert-True ($result.ExcludedByReason.UnreadableDirectory -eq 1 -and $result.ExcludedByReason.UnsupportedName -eq 1) 'Directory/name exclusions were not recorded.'
            Assert-True ([IO.Directory]::Exists((Join-Path $f.Destination 'nested')) -and -not [IO.File]::Exists((Join-Path $f.Destination 'nested\b.txt'))) 'Unreadable directory contents were claimed.'
            & $module {
                function script:Get-RecoveryDirectoryEntries {
                    param([string]$Path)
                    if ($Path.EndsWith('\nested')) { throw 'Simulated non-I/O failure.' }
                    & $script:RecoveryOriginalEntries $Path
                }
            }
            Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination (Join-Path $f.Root 'second') -RecordUnsupported } 'non-I/O failure'
        } finally { & $module { param($Body) Set-Item Function:script:Get-RecoveryDirectoryEntries $Body } $originalEntries }
    }
    Test-Case 'Record mode keeps limits as failures and counts exclusions toward MaxFiles' {
        $f = New-Fixture
        New-Item -ItemType Junction -Path (Join-Path $f.Source 'link') -Target (Join-Path $f.Source 'nested') | Out-Null
        Assert-Throws { Invoke-PnwcVerifiedRecovery -Source $f.Source -Destination $f.Destination -RecordUnsupported -MaxFiles 3 } 'MaxFiles|limit'
        Assert-True (-not [IO.Directory]::Exists($f.Destination)) 'Limit failure created destination.'
    }
    Test-Case 'Case envelope and CLI exit report Partial/10 for recorded exclusions' {
        $f = New-Fixture
        New-Item -ItemType Junction -Path (Join-Path $f.Source 'link') -Target (Join-Path $f.Source 'nested') | Out-Null
        $caseRoot = Join-Path $f.Root 'cases'
        $shell = (Get-Process -Id $PID).Path
        $prior = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $output = & $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $repo 'Invoke-VerifiedRecovery.ps1') -Source $f.Source -Destination $f.Destination -CaseRoot $caseRoot -CaseId 'CASE-103' -RecordUnsupported 2>&1 | Out-String
            $exit = $LASTEXITCODE
        } finally { $ErrorActionPreference = $prior }
        Assert-True ($exit -eq 10) "CLI exit was $exit, expected 10. $output"
        $stage = @(Get-ChildItem -LiteralPath (Join-Path $caseRoot 'CASE-103\Results') -Filter '*.json' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json })
        Assert-True ($stage.Count -eq 1 -and $stage[0].status -eq 'Partial' -and $stage[0].exitCode -eq 10 -and $stage[0].nativeExitCode -eq 10) 'Case envelope is not Partial/10.'
        Assert-True ($stage[0].summary -match 'NOT recovered' -and $stage[0].details.Excluded -eq 1) 'Case summary hides the exclusion.'
    }
} finally {
    # Resolve and fence before recursive cleanup; all data is this test's own
    # ordinary disposable fixture (including its disposable junctions).
    $absoluteFixture = [IO.Path]::GetFullPath($fixture)
    $prefix = [IO.Path]::GetFullPath($tempRoot).TrimEnd('\') + '\PNWC_VerifiedRecovery_'
    if (-not $absoluteFixture.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe fixture cleanup path.' }
    # Remove junction entries themselves first; never traverse their targets.
    Get-ChildItem -LiteralPath $absoluteFixture -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint } | ForEach-Object {
        [IO.Directory]::Delete($_.FullName)
    }
    Remove-Item -LiteralPath $absoluteFixture -Recurse -Force
}
Write-Host ("{0}/{1} verified-recovery checks passed on PowerShell {2}" -f ($checks - $failures.Count), $checks, $PSVersionTable.PSVersion)
if ($failures.Count) { $failures | ForEach-Object { Write-Host $_ }; exit 1 }
exit 0

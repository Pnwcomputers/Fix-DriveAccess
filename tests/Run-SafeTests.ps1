#Requires -Version 5.1
<#
.SYNOPSIS
    Runs regression tests without elevation or permission changes.
.DESCRIPTION
    Loads function definitions through the PowerShell AST. Main-flow tests
    replace every native tool, ACL operation, privilege probe and hardware
    probe with test doubles. Only ordinary disposable files are created.
    This is an automation gate, not a replacement for -Mode SelfTest on a
    disposable bench fixture before client use.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$script:Failures = New-Object System.Collections.Generic.List[string]
$script:Checks = 0
$script:SourcePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Fix-DriveAccess.ps1'
$tokens = $null
$parseErrors = $null
$script:Ast = [System.Management.Automation.Language.Parser]::ParseFile(
    $script:SourcePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) { throw ($parseErrors | Out-String) }
$script:Source = [System.IO.File]::ReadAllText($script:SourcePath)
$script:Functions = @($script:Ast.EndBlock.Statements | Where-Object {
    $_ -is [System.Management.Automation.Language.FunctionDefinitionAst]
})

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -ne $Actual) {
        throw ("{0}: expected <{1}>, got <{2}>" -f $Message, $Expected, $Actual)
    }
}

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    $script:Checks++
    try {
        & $Body
        Write-Host "PASS $Name" -ForegroundColor Green
    } catch {
        $script:Failures.Add("${Name}: $($_.Exception.Message)")
        Write-Host "FAIL ${Name}: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Import-TestFunction {
    param([string]$Name)
    $definition = @($script:Functions | Where-Object { $_.Name -eq $Name })
    if ($definition.Count -ne 1) { throw "Expected one function named $Name" }
    # The caller dot-sources this scriptblock so the definition stays local
    # to its test scope. The production script's main block never executes.
    return [scriptblock]::Create($definition[0].Extent.Text)
}

$script:Fixture = Join-Path $env:TEMP ('FixDriveAccess_SelfTest_safe-regression_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $script:Fixture | Out-Null
$script:Fixture = [System.IO.Path]::GetFullPath($script:Fixture)
$script:Target = Join-Path $script:Fixture 'source'
$script:Destination = Join-Path $script:Fixture 'recovered'
New-Item -ItemType Directory -Path $script:Target | Out-Null
New-Item -ItemType Directory -Path $script:Destination | Out-Null
$script:RestoreFile = Join-Path $script:Fixture 'saved.acl'
Set-Content -LiteralPath $script:RestoreFile -Value 'fake ACL backup; never passed to icacls'

# Preserve the original parameter block, initialization and main logic, but
# replace native operations with fail-closed doubles before main can run.
$mainMarker = '# =================================================================== main ===='
$mainOffset = $script:Source.IndexOf($mainMarker, [StringComparison]::Ordinal)
if ($mainOffset -lt 0) { throw 'Main boundary was not found; refusing to run script.' }
$firstFunctionOffset = ($script:Functions | Select-Object -First 1).Extent.StartOffset
$prefix = $script:Source.Substring(0, $firstFunctionOffset)
$definitions = ($script:Functions | ForEach-Object { $_.Extent.Text }) -join "`r`n"
$main = $script:Source.Substring($mainOffset)

# A scriptblock exit would terminate the test runner. Transform only exit AST
# nodes into recognizable exceptions, preserving each production exit value.
$mainTokens = $null
$mainErrors = $null
$mainAst = [System.Management.Automation.Language.Parser]::ParseInput($main, [ref]$mainTokens, [ref]$mainErrors)
$exits = @($mainAst.FindAll({ param($node)
    $node -is [System.Management.Automation.Language.ExitStatementAst]
}, $true) | Sort-Object { $_.Extent.StartOffset } -Descending)
foreach ($node in $exits) {
    $value = if ($node.Pipeline) { $node.Pipeline.Extent.Text } else { '0' }
    $replacement = 'throw ("SAFE_TEST_EXIT:" + [string](' + $value + '))'
    $main = $main.Remove($node.Extent.StartOffset, $node.Extent.Text.Length).Insert($node.Extent.StartOffset, $replacement)
}

$doubles = @'
function Test-Elevated { return $true }
function Test-AclEnforcement { return [pscustomobject]@{ Enforced = $true; Detail = 'test double' } }
function Test-DriveHealth { throw 'Hardware probe must not run in safe tests.' }
function Set-TokenPrivilege { throw 'Privilege changes must not run in safe tests.' }
function Invoke-SelfTest { throw 'The destructive bench self-test must not run in safe tests.' }
function Write-Log { param($Message, $Level = 'INFO'); $script:Fake.Messages.Add([string]$Message) }
function Write-Banner { param($Text, $Color); $script:Fake.Messages.Add([string]$Text) }
function Read-Host { param($Prompt); $script:Fake.Prompts++; return 'YES' }
function Get-Volume { param($DriveLetter); return [pscustomobject]@{ FileSystemLabel = 'SafeTest'; Size = 1024; SizeRemaining = 1024 } }
function Get-Acl { param($LiteralPath); return [pscustomobject]@{ Owner = 'test-owner'; Sddl = 'test-sddl'; Access = @() } }
function Test-OwnerRightsAce { param($ItemPath); return $false }
function Get-OrphanSidSummary { param($Root, $MaxDepth); return @{} }
function Get-LongPaths { param($Root, $MaxDepth); return ,(New-Object System.Collections.Generic.List[string]) }
function Get-DeniedPaths {
    param($Root, $MaxDepth)
    $index = [Math]::Min($script:Fake.ScanCalls, $script:Fake.Scans.Count - 1)
    $script:Fake.ScanCalls++
    $script:ScanIssues = New-Object System.Collections.Generic.List[object]
    if ($script:Fake.IncompleteScan) {
        $script:ScanIssues.Add([pscustomobject]@{ Path = $Root; Operation = 'test'; Kind = 'Error'; Message = 'simulated I/O failure' })
    }
    if ($script:Fake.ReparseScan) {
        $script:ScanIssues.Add([pscustomobject]@{ Path = $Root; Operation = 'Traverse'; Kind = 'ReparsePoint'; Message = 'simulated junction' })
    }
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($relative in $script:Fake.Scans[$index]) { $result.Add((Join-Path $Root $relative)) }
    return ,$result
}
function Test-OrdinaryFolder { param($LiteralPath); return ($script:Fake.LinkFolders -notcontains (Split-Path $LiteralPath -Leaf)) }
function Get-TreeLinkCheck {
    param($Root)
    $index = [Math]::Min($script:Fake.TreeCalls, $script:Fake.TreeLinks.Count - 1)
    $script:Fake.TreeCalls++
    return [pscustomobject]@{ Links = @($script:Fake.TreeLinks[$index]); Unchecked = @($script:Fake.TreeUnchecked) }
}
function Get-Inventory {
    param($Root, $MaxDepth)
    $script:Fake.InventoryCalls++
    if ($script:Fake.Loss -and $script:Fake.InventoryCalls -gt 1) {
        return [pscustomobject]@{ Files = 1; Dirs = 1; Bytes = 10 }
    }
    return [pscustomobject]@{ Files = 2; Dirs = 1; Bytes = 20 }
}
function Save-PermissionSnapshot { param($Root, $MaxDepth, $OutFile, $Stage); return 2 }
function Compare-PermissionSnapshots {
    param($BeforeCsv, $AfterCsv, $OutFile)
    return [pscustomobject]@{
        Vanished = $script:Fake.Vanished; Appeared = $script:Fake.Appeared
        OwnerChanged = $script:Fake.OwnerChanged; SddlChanged = 0; AttributesChanged = $script:Fake.AttributesChanged
    }
}
function Invoke-Native {
    param($Exe, $Arguments, [switch]$Quiet, [switch]$AlwaysRun)
    $executed = -not $script:DryRun -or $AlwaysRun
    $script:Fake.NativeCalls.Add([pscustomobject]@{ Exe = $Exe; Arguments = @($Arguments); Executed = $executed })
    if (-not $executed) { return 0 }
    if ($Arguments -contains '/save') {
        $i = [array]::IndexOf($Arguments, '/save')
        Set-Content -LiteralPath $Arguments[$i + 1] -Value 'safe fake backup' -WhatIf:$false
        return $script:Fake.SaveCode
    }
    return $script:Fake.NativeCode
}
'@
$script:MainHarness = [scriptblock]::Create($prefix + "`r`n" + $definitions + "`r`n" + $doubles + "`r`n" + $main)

function Invoke-MainTest {
    param([string]$Mode, [hashtable]$Options = @{}, [hashtable]$State = @{})
    $script:Fake = @{
        Messages = New-Object System.Collections.Generic.List[string]
        NativeCalls = New-Object System.Collections.Generic.List[object]
        Prompts = 0; NativeCode = 0; SaveCode = 0; ScanCalls = 0; InventoryCalls = 0
        Scans = @(@('locked')); Loss = $false; Vanished = 0; Appeared = 0; OwnerChanged = 0; AttributesChanged = 0
        IncompleteScan = $false; ReparseScan = $false
        LinkFolders = @(); TreeCalls = 0; TreeLinks = @(, @()); TreeUnchecked = @()
    }
    foreach ($key in $State.Keys) { $script:Fake[$key] = $State[$key] }
    $backup = Join-Path $script:Fixture ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $backup | Out-Null
    $parameters = @{
        Path = $script:Target; Mode = $Mode; BackupDir = $backup
        Destination = $script:Destination; RestoreFrom = $script:RestoreFile
        AllowSystemDriveForTesting = $true; SkipHealthCheck = $true; Force = $true
    }
    foreach ($key in $Options.Keys) { $parameters[$key] = $Options[$key] }
    $code = 0
    try { & $script:MainHarness @parameters *> $null }
    catch {
        if ($_.Exception.Message -match '^SAFE_TEST_EXIT:(\d+)$') { $code = [int]$Matches[1] }
        else { throw }
    }
    return [pscustomobject]@{ Code = $code; State = $script:Fake; Backup = $backup }
}

try {
    Test-Case 'Production script parses on the current PowerShell engine' {
        Assert-Equal 0 $parseErrors.Count 'Parser errors'
    }

    Test-Case 'OWNER RIGHTS detection uses the actual in-memory DACL trustee' {
        . (Import-TestFunction 'Test-OwnerRightsAce')
        # FileSecurity and its descriptor are fabricated in memory; no file is
        # opened and no permissions are read or written on a real path.
        $ownerRightsAcl = New-Object System.Security.AccessControl.FileSecurity
        $ownerRightsAcl.SetSecurityDescriptorSddlForm('O:SYG:SYD:(A;;RC;;;S-1-3-4)')
        $ordinaryAcl = New-Object System.Security.AccessControl.FileSecurity
        $ordinaryAcl.SetSecurityDescriptorSddlForm('O:SYG:SYD:(A;;RC;;;SY)')
        $similarSidAcl = New-Object System.Security.AccessControl.FileSecurity
        $similarSidAcl.SetSecurityDescriptorSddlForm('O:SYG:SYD:(A;;RC;;;S-1-3-40)')
        function Get-Acl {
            [CmdletBinding()]
            param([string]$LiteralPath)
            switch ($LiteralPath) {
                'owner-rights-fixture' { return $ownerRightsAcl }
                'ordinary-fixture' { return $ordinaryAcl }
                'similar-sid-fixture' { return $similarSidAcl }
                'unreadable-fixture' { throw 'Simulated ACL read failure' }
                default { throw "Unexpected fixture path: $LiteralPath" }
            }
        }
        $detected = Test-OwnerRightsAce 'owner-rights-fixture'
        $ordinary = Test-OwnerRightsAce 'ordinary-fixture'
        $similar = Test-OwnerRightsAce 'similar-sid-fixture'
        $unreadable = Test-OwnerRightsAce 'unreadable-fixture'
        Write-Host ("OWNER RIGHTS fixture (PowerShell {0}): SDDL={1}; detected={2}; ordinary={3}; similar SID={4}; unreadable={5}" -f `
            $PSVersionTable.PSVersion, $ownerRightsAcl.Sddl, $detected, $ordinary, $similar, $unreadable)
        Assert-Equal $true $detected 'S-1-3-4 trustee must be detected'
        Assert-Equal $false $ordinary 'Unrelated trustee must not be detected'
        Assert-Equal $false $similar 'Similar SID prefix must not be detected'
        Assert-Equal $false $unreadable 'ACL read failure must preserve false result'
    }

    foreach ($modeToTest in @('Report', 'Repair', 'Restore', 'Rescue', 'SelfTest')) {
        Test-Case "$modeToTest -WhatIf never calls a native tool or asks for input" {
            $result = Invoke-MainTest -Mode $modeToTest -Options @{ WhatIf = $true; Force = $false }
            Assert-Equal 0 $result.Code 'WhatIf exit'
            Assert-Equal 0 $result.State.NativeCalls.Count 'Native calls'
            Assert-Equal 0 $result.State.Prompts 'Prompts'
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $result.Backup -Force).Count 'WhatIf artefacts'
        }
    }

    Test-Case 'Restore propagates native failure' {
        $result = Invoke-MainTest -Mode Restore -State @{ NativeCode = 5 }
        Assert-Equal 1 $result.Code 'Restore exit'
        Assert-Equal 1 $result.State.NativeCalls.Count 'Restore invocation count'
    }
    Test-Case 'Restore -DryRun does not execute or prompt' {
        $result = Invoke-MainTest -Mode Restore -Options @{ DryRun = $true; Force = $false }
        Assert-Equal 0 $result.Code 'Restore dry-run exit'
        Assert-Equal 0 @($result.State.NativeCalls | Where-Object Executed).Count 'Executed commands'
        Assert-Equal 0 $result.State.Prompts 'Dry-run prompts'
    }
    Test-Case 'Force with explicit Confirm false remains unattended' {
        $result = Invoke-MainTest -Mode Restore -Options @{ Confirm = $false }
        Assert-Equal 0 $result.Code 'Restore exit'
        Assert-Equal 0 $result.State.Prompts 'Prompts'
    }

    foreach ($nativeStatus in @(0, 1, 3, 7, 8, 16)) {
        Test-Case "Rescue maps robocopy status $nativeStatus correctly" {
            $result = Invoke-MainTest -Mode Rescue -State @{ NativeCode = $nativeStatus }
            $expected = if ($nativeStatus -ge 8) { 1 } else { 0 }
            Assert-Equal $expected $result.Code 'Rescue exit'
            Assert-Equal 'robocopy.exe' $result.State.NativeCalls[0].Exe 'Rescue tool'
            Assert-True ($result.State.NativeCalls[0].Arguments -contains '/XJ') 'Rescue must exclude junctions'
            Assert-True ($result.State.NativeCalls[0].Arguments -contains '/COPY:DAT') 'Default copy security policy'
        }
    }
    Test-Case 'Rescue -DryRun lists only and never prompts' {
        $result = Invoke-MainTest -Mode Rescue -Options @{ DryRun = $true; Force = $false }
        Assert-Equal 0 $result.Code 'Rescue dry-run exit'
        Assert-True ($result.State.NativeCalls[0].Arguments -contains '/L') 'Missing list-only flag'
        Assert-Equal 0 $result.State.Prompts 'Prompts'
    }
    Test-Case 'Rescue fails when source permissions unexpectedly change' {
        $result = Invoke-MainTest -Mode Rescue -State @{ OwnerChanged = 1 }
        Assert-Equal 1 $result.Code 'Rescue verification exit'
    }
    Test-Case 'Rescue fails when source items vanish' {
        $result = Invoke-MainTest -Mode Rescue -State @{ Vanished = 1 }
        Assert-Equal 1 $result.Code 'Rescue vanished exit'
    }
    Test-Case 'Rescue fails when source attributes change without ACL changes' {
        $result = Invoke-MainTest -Mode Rescue -State @{ AttributesChanged = 1 }
        Assert-Equal 1 $result.Code 'Rescue attribute verification exit'
    }
    Test-Case 'Rescue fails when unexpected source items appear' {
        $result = Invoke-MainTest -Mode Rescue -State @{ Appeared = 1 }
        Assert-Equal 1 $result.Code 'Rescue appeared-item verification exit'
    }
    Test-Case 'Rescue rejects a destination inside its source' {
        $result = Invoke-MainTest -Mode Rescue -Options @{ Destination = (Join-Path $script:Target 'recovered') }
        Assert-Equal 1 $result.Code 'Nested destination exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'No copy before validation'
    }
    Test-Case 'Rescue rejects a destination containing its source' {
        $result = Invoke-MainTest -Mode Rescue -Options @{ Destination = $script:Fixture }
        Assert-Equal 1 $result.Code 'Ancestor destination exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'No copy before validation'
    }
    Test-Case 'Rescue allows a separate sibling whose name shares the source prefix' {
        $result = Invoke-MainTest -Mode Rescue -Options @{ Destination = ($script:Target + '-recovered') }
        Assert-Equal 0 $result.Code 'Sibling destination exit'
        Assert-Equal 1 $result.State.NativeCalls.Count 'Sibling copy invocation'
    }
    Test-Case 'Rescue rejects a nonempty destination without modifying existing data' {
        $existing = Join-Path $script:Fixture 'existing-recovery'
        New-Item -ItemType Directory -Path $existing | Out-Null
        $file = Join-Path $existing 'customer.txt'
        Set-Content -LiteralPath $file -Value 'preserve this file'
        [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::Hidden)
        $result = Invoke-MainTest -Mode Rescue -Options @{ Destination = $existing }
        Assert-Equal 1 $result.Code 'Populated destination exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'No native copy'
        Assert-Equal 0 @(Get-ChildItem -LiteralPath $result.Backup -Force).Count 'No run artefacts'
        Assert-Equal 'preserve this file' (Get-Content -LiteralPath $file -Force) 'Existing file unchanged'
        $preview = Invoke-MainTest -Mode Rescue -Options @{ Destination = $existing; DryRun = $true }
        Assert-Equal 1 $preview.Code 'Populated dry-run destination exit'
        Assert-Equal 0 $preview.State.NativeCalls.Count 'No native preview'
    }
    Test-Case 'Rescue rejects a destination containing an empty subdirectory' {
        $existing = Join-Path $script:Fixture 'existing-directory'
        New-Item -ItemType Directory -Path (Join-Path $existing 'empty-child') -Force | Out-Null
        $result = Invoke-MainTest -Mode Rescue -Options @{ Destination = $existing }
        Assert-Equal 1 $result.Code 'Populated directory exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'No native copy'
    }
    Test-Case 'Rescue rejects a destination that is a file' {
        $file = Join-Path $script:Fixture 'not-a-directory.txt'
        Set-Content -LiteralPath $file -Value 'preserve this file'
        $result = Invoke-MainTest -Mode Rescue -Options @{ Destination = $file }
        Assert-Equal 1 $result.Code 'File destination exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'No native copy'
        Assert-Equal 'preserve this file' (Get-Content -LiteralPath $file) 'Existing file unchanged'
    }
    Test-Case 'Rescue destination guard refuses a volume root' {
        . (Import-TestFunction 'Get-NormalizedFileSystemPath')
        . (Import-TestFunction 'Assert-NoReparsePoint')
        . (Import-TestFunction 'Assert-EmptyRescueDestination')
        $rejected = $false
        try { Assert-EmptyRescueDestination ([System.IO.Path]::GetPathRoot($script:Fixture)) }
        catch { $rejected = $_.Exception.Message -match 'dedicated recovery folder' }
        Assert-True $rejected 'Volume root must be rejected'
    }
    Test-Case 'Logging inside the source is rejected before creating artefacts' {
        $insideSource = Join-Path $script:Target 'logs'
        $result = Invoke-MainTest -Mode Report -Options @{ BackupDir = $insideSource }
        Assert-Equal 1 $result.Code 'Source backup directory exit'
        Assert-True (-not (Test-Path -LiteralPath $insideSource)) 'Rejected source log directory was created'
    }
    Test-Case 'Rescue rejects overlapping recovery and log folders' {
        $result = Invoke-MainTest -Mode Rescue -Options @{ BackupDir = $script:Destination }
        Assert-Equal 1 $result.Code 'Recovery/log overlap exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'No copy before validation'
    }
    Test-Case 'A reused backup directory cannot overwrite prior logs or restore input' {
        $previousRun = Join-Path $script:Fixture 'previous-run'
        New-Item -ItemType Directory -Path $previousRun | Out-Null
        $previousLog = Join-Path $previousRun 'run.log'
        $previousAcl = Join-Path $previousRun 'permissions.acl'
        Set-Content -LiteralPath $previousLog -Value 'keep previous log'
        Set-Content -LiteralPath $previousAcl -Value 'keep previous backup'
        $result = Invoke-MainTest -Mode Restore -Options @{ BackupDir = $previousRun; RestoreFrom = $previousAcl }
        Assert-Equal 1 $result.Code 'Reused backup exit'
        Assert-Equal 'keep previous log' (Get-Content -LiteralPath $previousLog) 'Preserved prior log'
        Assert-Equal 'keep previous backup' (Get-Content -LiteralPath $previousAcl) 'Preserved restore input'
        Assert-Equal 0 $result.State.NativeCalls.Count 'No restore after validation failure'
    }
    Test-Case 'Repair fails when denied locations remain' {
        $result = Invoke-MainTest -Mode Repair
        Assert-Equal 1 $result.Code 'Repair incomplete exit'
    }
    Test-Case 'Repair fails when visible files or bytes decrease' {
        $result = Invoke-MainTest -Mode Repair -State @{ Scans = @(@('locked'), @(), @()); Loss = $true }
        Assert-Equal 1 $result.Code 'Repair loss exit'
    }
    Test-Case 'Repair fails when snapshot items vanish' {
        $result = Invoke-MainTest -Mode Repair -State @{ Scans = @(@('locked'), @(), @()); Vanished = 1 }
        Assert-Equal 1 $result.Code 'Repair vanished exit'
    }
    Test-Case 'Repair native failures cannot produce a successful exit' {
        $result = Invoke-MainTest -Mode Repair -State @{ Scans = @(@('locked'), @(), @()); NativeCode = 5 }
        Assert-Equal 1 $result.Code 'Repair native failure exit'
    }
    Test-Case 'Repair keeps progressing when unlocking a parent reveals more children' {
        $result = Invoke-MainTest -Mode Repair -State @{
            Scans = @(@('locked'), @('locked'), @('locked\child-a', 'locked\child-b'), @(), @())
        }
        Assert-Equal 0 $result.Code 'Nested repair exit'
        Assert-Equal 3 @($result.State.NativeCalls | Where-Object { $_.Exe -eq 'takeown.exe' }).Count 'Parent and child ownership attempts'
    }
    Test-Case 'Repair grants on single folders until the whole tree has been checked' {
        $result = Invoke-MainTest -Mode Repair -State @{
            Scans = @(@('locked'), @('locked'), @('locked\child'), @(), @())
        }
        Assert-Equal 0 $result.Code 'Repair exit'
        $calls = $result.State.NativeCalls.ToArray()
        $recursive = @($calls | Where-Object { $_.Arguments -contains '/grant' -and $_.Arguments -contains '/T' })
        Assert-Equal 1 $recursive.Count 'Recursive grants'
        Assert-Equal $script:Target $recursive[0].Arguments[0] 'Recursive grant target'
        Assert-True ([object]::ReferenceEquals($recursive[0], $calls[$calls.Count - 1])) 'The recursive grant must come after every unlock'
        Assert-Equal 2 $result.State.TreeCalls 'Tree checks before the first change and before the recursive grant'
    }
    Test-Case 'Repair stops before the recursive grant when an unlocked folder held a link' {
        $result = Invoke-MainTest -Mode Repair -State @{ Scans = @(@('locked'), @(), @()); TreeLinks = @(@(), @('locked\link')) }
        Assert-Equal 1 $result.Code 'Repair exit'
        Assert-Equal 0 @($result.State.NativeCalls | Where-Object { $_.Arguments -contains '/grant' -and $_.Arguments -contains '/T' }).Count 'Recursive grants'
    }
    Test-Case 'Repair stops before the recursive grant when a folder cannot be listed' {
        $result = Invoke-MainTest -Mode Repair -State @{ Scans = @(@('locked'), @(), @()); TreeUnchecked = @('deep') }
        Assert-Equal 1 $result.Code 'Repair exit'
        Assert-Equal 0 @($result.State.NativeCalls | Where-Object { $_.Arguments -contains '/grant' -and $_.Arguments -contains '/T' }).Count 'Recursive grants'
    }
    Test-Case 'Repair refuses a link below the scan depth before any native changes' {
        $result = Invoke-MainTest -Mode Repair -State @{ TreeLinks = @(, @('a\b\c\d\e\link')) }
        Assert-Equal 1 $result.Code 'Repair exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'Repair native calls'
    }
    Test-Case 'Repair leaves a denied item alone when it is a link or cannot be identified' {
        $result = Invoke-MainTest -Mode Repair -State @{ LinkFolders = @('locked') }
        Assert-Equal 1 $result.Code 'Repair exit'
        Assert-Equal 0 @($result.State.NativeCalls | Where-Object { $_.Arguments -notcontains '/save' }).Count 'Changing commands'
    }
    Test-Case 'Repair and Restore icacls calls act on symbolic links themselves' {
        $repair = Invoke-MainTest -Mode Repair -State @{ Scans = @(@('locked'), @('locked'), @(), @()) }
        $restore = Invoke-MainTest -Mode Restore
        $calls = @($repair.State.NativeCalls.ToArray() + $restore.State.NativeCalls.ToArray() | Where-Object { $_.Exe -eq 'icacls.exe' })
        Assert-Equal 5 $calls.Count 'icacls calls'
        Assert-Equal 0 @($calls | Where-Object { $_.Arguments -notcontains '/L' }).Count 'icacls calls without /L'
    }
    Test-Case 'Repair -DryRun prints the plan without executing it' {
        $result = Invoke-MainTest -Mode Repair -Options @{ DryRun = $true; Force = $false }
        Assert-Equal 0 $result.Code 'Repair dry-run exit'
        Assert-Equal 0 @($result.State.NativeCalls | Where-Object Executed).Count 'Executed commands'
        Assert-Equal 5 $result.State.NativeCalls.Count 'Previewed commands'
    }
    Test-Case 'Report fails an incomplete scan instead of issuing a clean exit' {
        $result = Invoke-MainTest -Mode Report -State @{ Scans = @(@()); IncompleteScan = $true }
        Assert-Equal 1 $result.Code 'Incomplete report exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'Report native calls'
    }
    Test-Case 'Repair refuses an incomplete scan before any native changes' {
        $result = Invoke-MainTest -Mode Repair -State @{ IncompleteScan = $true }
        Assert-Equal 1 $result.Code 'Incomplete repair exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'Repair native calls'
    }
    Test-Case 'Repair refuses a tree containing a skipped junction' {
        $result = Invoke-MainTest -Mode Repair -State @{ ReparseScan = $true }
        Assert-Equal 1 $result.Code 'Junction repair exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'Repair native calls'
    }
    Test-Case 'Scanner retains I/O failures and clears stale issues on the next scan' {
        . (Import-TestFunction 'Test-IsAccessDenied')
        . (Import-TestFunction 'Get-DeniedPaths')
        function Write-Log { param($Message, $Level) }
        $script:LogFile = $null
        $denied = Get-DeniedPaths -Root (Join-Path $script:Fixture 'does-not-exist') -MaxDepth 2
        Assert-Equal 0 $denied.Count 'Non-access error is not a denied path'
        Assert-Equal 1 $script:ScanIssues.Count 'Recorded I/O failures'
        Assert-Equal 'Error' $script:ScanIssues[0].Kind 'Issue kind'
        Assert-True (-not [string]::IsNullOrEmpty($script:ScanIssues[0].ErrorType)) 'Missing exception diagnostics'
        $denied = Get-DeniedPaths -Root $script:Target -MaxDepth 2
        Assert-Equal 0 $denied.Count 'Accessible root'
        Assert-Equal 0 $script:ScanIssues.Count 'Issues must reset for each scan'
    }
    Test-Case 'Permission comparison reports attribute-only drift' {
        . (Import-TestFunction 'Compare-PermissionSnapshots')
        function Write-Log { param($Message, $Level) }
        $beforeCsv = Join-Path $script:Fixture 'before.csv'
        $afterCsv = Join-Path $script:Fixture 'after.csv'
        $report = Join-Path $script:Fixture 'comparison.txt'
        [pscustomobject]@{ Path = 'fixture'; Owner = 'owner'; Sddl = 'sddl'; Attributes = 'Archive' } |
            Export-Csv -LiteralPath $beforeCsv -NoTypeInformation
        [pscustomobject]@{ Path = 'fixture'; Owner = 'owner'; Sddl = 'sddl'; Attributes = 'Hidden' } |
            Export-Csv -LiteralPath $afterCsv -NoTypeInformation
        $diff = Compare-PermissionSnapshots -BeforeCsv $beforeCsv -AfterCsv $afterCsv -OutFile $report
        Assert-Equal 1 $diff.AttributesChanged 'Attribute changes'
        Assert-Equal 0 $diff.OwnerChanged 'Owner changes'
        Assert-Equal 0 $diff.SddlChanged 'ACL changes'
        Assert-True ((Get-Content -LiteralPath $report -Raw) -match 'Hidden') 'Change report lacks new attributes'
    }

    Test-Case 'Containment respects path boundaries, roots and case' {
        . (Import-TestFunction 'Get-NormalizedFileSystemPath')
        . (Import-TestFunction 'Test-PathWithin')
        Assert-True (Test-PathWithin -Candidate 'C:\Temp\Child' -Parent 'c:\temp\') 'Child containment'
        Assert-True (Test-PathWithin -Candidate 'C:\Temp' -Parent 'c:\temp') 'Equal paths'
        Assert-True (Test-PathWithin -Candidate 'C:\Temp' -Parent 'C:\') 'Drive-root containment'
        Assert-True (-not (Test-PathWithin -Candidate 'C:\TempSibling' -Parent 'C:\Temp')) 'Sibling prefix must not count as a child'
        Assert-True (-not (Test-PathWithin -Candidate 'D:\Temp' -Parent 'C:\Temp')) 'Different drive containment'
    }
    Test-Case 'Filesystem normalization follows PowerShell location for relative paths' {
        . (Import-TestFunction 'Get-NormalizedFileSystemPath')
        Push-Location -LiteralPath $script:Target
        try {
            $expected = [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath '..\recovered'))
            Assert-Equal $expected (Get-NormalizedFileSystemPath -LiteralPath '..\recovered') 'Relative output path'
        } finally { Pop-Location }
    }
    Test-Case 'Existing ancestor aliases cannot hide source and output overlap' {
        . (Import-TestFunction 'Get-NormalizedFileSystemPath')
        . (Import-TestFunction 'Test-PathWithin')
        # Windows commonly supplies an 8.3 spelling in TEMP. The same test
        # remains useful on CI hosts whose TEMP is already spelled in full:
        # normalization must also preserve missing descendant components.
        Push-Location -LiteralPath $script:Fixture
        try { $longFixture = (Get-Location).ProviderPath }
        finally { Pop-Location }
        $newChild = Join-Path $script:Fixture 'not-created\output'
        $longChild = Join-Path $longFixture 'not-created\output'
        Assert-Equal $longChild (Get-NormalizedFileSystemPath -LiteralPath $newChild) 'Existing ancestor normalization'
        Assert-True (Test-PathWithin -Candidate $newChild -Parent $longFixture) 'Mixed-spelling source containment'
        Assert-True (Test-PathWithin -Candidate $longChild -Parent $script:Fixture) 'Mixed-spelling output containment'
    }
    Test-Case 'Unresolved short aliases fail closed rather than conceal overlap' {
        . (Import-TestFunction 'Get-NormalizedFileSystemPath')
        $aliasDirectory = Join-Path $script:Fixture ('alias-expansion-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($aliasDirectory)
        $fileSystem = New-Object -ComObject Scripting.FileSystemObject
        try { $short = $fileSystem.GetFolder($aliasDirectory).ShortPath }
        finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($fileSystem) }
        Push-Location -LiteralPath $aliasDirectory
        try { $long = (Get-Location).ProviderPath } finally { Pop-Location }
        $normal = $null; $failure = $null
        try { $normal = Get-NormalizedFileSystemPath $short } catch { $failure = $_ }
        if ($failure) {
            Assert-True ($failure.Exception.Message -match 'Cannot normalize short path') 'Missing fail-closed short-path diagnostic'
        } else {
            Assert-Equal $long $normal 'Resolved alias must have the full canonical spelling'
        }
    }
    Test-Case 'Device namespace paths and provider-prefixed variants are rejected' {
        . (Import-TestFunction 'Get-NormalizedFileSystemPath')
        foreach ($devicePath in @('\\?\C:\fixture', '\\.\C:\fixture', '//?/C:/fixture', '//./C:/fixture',
                'FileSystem::\\?\C:\fixture', 'FileSystem::\\.\C:\fixture')) {
            $caught = $null
            try { Get-NormalizedFileSystemPath -LiteralPath $devicePath | Out-Null }
            catch { $caught = $_ }
            Assert-True ($null -ne $caught) "Device namespace accepted: $devicePath"
            Assert-True ($caught.Exception.Message -match 'Device namespace') "Missing namespace diagnostic: $devicePath"
        }
    }
    Test-Case 'Main rejects a device namespace source before any native operation' {
        $result = Invoke-MainTest -Mode Repair -Options @{ Path = '\\?\C:\fixture' }
        Assert-Equal 1 $result.Code 'Device namespace source exit'
        Assert-Equal 0 $result.State.NativeCalls.Count 'Native calls before namespace rejection'
        Assert-Equal 0 $result.State.Prompts 'Prompts before namespace rejection'
    }
    Test-Case 'Scanner skips junction roots and nested links without following them' {
        . (Import-TestFunction 'Test-IsAccessDenied')
        . (Import-TestFunction 'Get-DeniedPaths')
        function Write-Log { param($Message, $Level) }
        $script:LogFile = $null
        $linkedTree = Join-Path $script:Fixture 'linked-tree'
        $junction = Join-Path $linkedTree 'junction'
        New-Item -ItemType Directory -Path $linkedTree | Out-Null
        New-Item -ItemType Junction -Path $junction -Target $script:Destination | Out-Null
        try {
            $denied = Get-DeniedPaths -Root $linkedTree -MaxDepth 3
            Assert-Equal 0 $denied.Count 'Nested junction is not permission denied'
            Assert-Equal 1 $script:ScanIssues.Count 'Nested junction warning'
            Assert-Equal 'ReparsePoint' $script:ScanIssues[0].Kind 'Nested junction kind'
            $denied = Get-DeniedPaths -Root $junction -MaxDepth 3
            Assert-Equal 0 $denied.Count 'Root junction is not permission denied'
            Assert-Equal 1 $script:ScanIssues.Count 'Root junction warning'
            Assert-Equal 'ReparsePoint' $script:ScanIssues[0].Kind 'Root junction kind'
        } finally { Remove-Item -LiteralPath $junction -Force }
    }
    Test-Case 'Tree check finds links at any depth without following them' {
        . (Import-TestFunction 'Get-TreeLinkCheck')
        . (Import-TestFunction 'Test-OrdinaryFolder')
        $tree = Join-Path $script:Fixture 'tree-check'
        $deep = $tree
        foreach ($name in 1..7) { $deep = Join-Path $deep "level$name" }
        New-Item -ItemType Directory -Path $deep -Force | Out-Null
        $clean = Get-TreeLinkCheck -Root $tree
        Assert-Equal 0 $clean.Links.Count 'Links in an ordinary tree'
        Assert-Equal 0 $clean.Unchecked.Count 'Unchecked folders in an ordinary tree'
        $junction = Join-Path $deep 'junction'
        New-Item -ItemType Junction -Path $junction -Target $script:Fixture | Out-Null
        try {
            $found = Get-TreeLinkCheck -Root $tree
            Assert-Equal 1 $found.Links.Count 'Links found'
            Assert-Equal $junction $found.Links[0] 'Link path'
            Assert-Equal 0 $found.Unchecked.Count 'Unchecked folders'
            Assert-True (-not (Test-OrdinaryFolder -LiteralPath $junction)) 'A junction is not an ordinary folder'
            Assert-True (Test-OrdinaryFolder -LiteralPath $deep) 'An ordinary folder'
            Assert-True (-not (Test-OrdinaryFolder -LiteralPath (Join-Path $tree 'missing'))) 'An unreadable item is not assumed ordinary'
            Assert-Equal 1 (Get-TreeLinkCheck -Root (Join-Path $tree 'missing')).Unchecked.Count 'A folder that cannot be read is reported'
        } finally { [System.IO.Directory]::Delete($junction) } # Remove-Item can fail on a junction in PowerShell 5.1
    }
    Test-Case 'Output path validation rejects a junction ancestor before the leaf exists' {
        . (Import-TestFunction 'Get-NormalizedFileSystemPath')
        . (Import-TestFunction 'Assert-NoReparsePoint')
        $junction = Join-Path $script:Fixture 'output-link'
        New-Item -ItemType Junction -Path $junction -Target $script:Destination | Out-Null
        try {
            $caught = $null
            try { Assert-NoReparsePoint -LiteralPath (Join-Path $junction 'not-created\output') }
            catch { $caught = $_ }
            Assert-True ($null -ne $caught) 'Missing junction ancestor failure'
            Assert-True ($caught.Exception.Message -match 'Reparse') 'Missing junction diagnostics'
            Assert-NoReparsePoint -LiteralPath (Join-Path $script:Destination 'not-created\output')
        } finally { Remove-Item -LiteralPath $junction -Force }
    }
    Test-Case 'Destructive-switch guard passes the shipped scripts' {
        & (Join-Path $PSScriptRoot 'Test-DestructiveSwitches.ps1') *> $null
        Assert-Equal 0 $LASTEXITCODE 'Guard exit'
    }
    $guardCases = @(
        @{ Name = '/PURGE on the continuation line of the robocopy exclusions'
            Find = "(Join-Path `$Target '`$RECYCLE.BIN'))"; Replace = "(Join-Path `$Target '`$RECYCLE.BIN'), '/PURGE')" }
        @{ Name = '/reset in the grant arguments'
            Find = "`$grantArgs = @()"; Replace = "`$grantArgs = @('/reset')" }
        @{ Name = '/grant:r in the grant arguments'
            Find = "`$grantArgs += @('/grant',"; Replace = "`$grantArgs += @('/grant:r'," }
        @{ Name = 'takeown /R /D on a real folder with -AlwaysRun on the line'
            Find = "@('/F', `$d, '/A') -Quiet"; Replace = "@('/F', `$d, '/R', '/D', 'Y', '/A') -Quiet -AlwaysRun" }
        @{ Name = '/MIR in the first robocopy arguments'
            Find = "'/E', '/B', '/R:1'"; Replace = "'/MIR', '/B', '/R:1'" }
        @{ Name = 'a self-test folder that is no longer below TEMP'
            Find = "`$root   = Join-Path `$env:TEMP"; Replace = "`$root   = Join-Path `$Path" }
    )
    foreach ($guardCase in $guardCases) {
        Test-Case "Destructive-switch guard catches $($guardCase.Name)" {
            $edited = Join-Path $script:Fixture 'guard-case.ps1'
            Assert-True ($script:Source.Contains($guardCase.Find)) 'The text to edit is no longer in the script'
            [System.IO.File]::WriteAllText($edited, $script:Source.Replace($guardCase.Find, $guardCase.Replace))
            & (Join-Path $PSScriptRoot 'Test-DestructiveSwitches.ps1') -Path $edited *> $null
            Assert-Equal 1 $LASTEXITCODE 'Guard exit'
        }
    }
    Test-Case 'Native arguments preserve empty values, embedded quotes and trailing backslashes' {
        . (Import-TestFunction 'ConvertTo-NativeArgument')
        . (Import-TestFunction 'Invoke-Native')
        function Write-Log { param($Message, $Level) }
        $script:DryRun = $false
        $script:LogFile = Join-Path $script:Fixture 'native-argv.log'
        $echoScript = Join-Path $script:Fixture 'echo-arguments.ps1'
        Set-Content -LiteralPath $echoScript -Value @'
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Values)
Write-Output ('SAFE_ARGV:' + (ConvertTo-Json -Compress -InputObject @([Environment]::GetCommandLineArgs())))
exit 7
'@
        $executable = (Get-Process -Id $PID).Path
        $values = @('', 'plain', 'has spaces', 'C:\directory with spaces\', 'embedded"quote', 'backslash\"quote')
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $echoScript) + $values
        $rc = Invoke-Native -Exe $executable -Arguments $arguments -Quiet
        Assert-Equal 7 $rc 'Native exit code'
        $line = Get-Content -LiteralPath $script:LogFile | Where-Object { $_.StartsWith('SAFE_ARGV:') } | Select-Object -Last 1
        Assert-True (-not [string]::IsNullOrEmpty($line)) 'No argv marker in the native log'
        $actual = ConvertFrom-Json -InputObject $line.Substring('SAFE_ARGV:'.Length)
        $offset = [array]::IndexOf($actual, $echoScript) + 1
        Assert-True ($offset -gt 0) ("Child script not found in argv: " + ($actual -join ' | '))
        Assert-Equal $values.Count ($actual.Count - $offset) 'Argument count'
        for ($i = 0; $i -lt $values.Count; $i++) {
            Assert-Equal $values[$i] $actual[$offset + $i] "Argument $i"
        }
    }
    Test-Case 'Native dry-run does not try to start a nonexistent executable' {
        . (Import-TestFunction 'ConvertTo-NativeArgument')
        . (Import-TestFunction 'Invoke-Native')
        function Write-Log { param($Message, $Level) }
        $script:DryRun = $true
        Assert-Equal 0 (Invoke-Native -Exe 'safe-test-nonexistent.exe' -Arguments @('a')) 'Dry-run return'
    }
    Test-Case 'Native startup errors name the executable' {
        . (Import-TestFunction 'ConvertTo-NativeArgument')
        . (Import-TestFunction 'Invoke-Native')
        function Write-Log { param($Message, $Level) }
        $script:DryRun = $false
        $script:LogFile = Join-Path $script:Fixture 'native-start-error.log'
        $caught = $null
        try { Invoke-Native -Exe 'safe-test-nonexistent.exe' -Arguments @('a') | Out-Null }
        catch { $caught = $_ }
        Assert-True ($null -ne $caught) 'Missing startup failure'
        Assert-True ($caught.Exception.Message -match 'safe-test-nonexistent') 'Startup error must identify the command'
    }
    Test-Case 'Native commands refuse to start when the run log cannot be opened' {
        . (Import-TestFunction 'ConvertTo-NativeArgument')
        . (Import-TestFunction 'Invoke-Native')
        function Write-Log { param($Message, $Level) }
        $script:DryRun = $false
        $script:LogFile = $script:Fixture # An existing directory cannot be opened as a log file.
        $caught = $null
        try { Invoke-Native -Exe 'safe-test-nonexistent.exe' -Arguments @('a') | Out-Null }
        catch { $caught = $_ }
        Assert-True ($null -ne $caught) 'Missing log failure'
        Assert-True ($caught.Exception.Message -match 'StreamWriter|denied|directory') 'The log failure must happen before executable lookup'
        Assert-True ($caught.Exception.Message.Contains($script:Fixture)) 'Missing failed log path'
    }
    Test-Case 'Run-log write failures are surfaced instead of silently discarded' {
        . (Import-TestFunction 'Write-Log')
        $script:LogFile = $script:Fixture
        $caught = $null
        try { Write-Log -Message 'safe regression log failure probe' 6> $null }
        catch { $caught = $_ }
        Assert-True ($null -ne $caught) 'Missing run-log write failure'
        Assert-True ($caught.Exception.Message -match 'Cannot write run log') 'Missing run-log failure diagnostic'
        Assert-True ($caught.Exception.Message.Contains($script:Fixture)) 'Missing failed log path'
    }
} finally {
    # Delete only this runner's unique, resolved disposable fixture. No input
    # path, drive root, ACL or external tool is involved in cleanup.
    $tempPrefix = [System.IO.Path]::GetFullPath($env:TEMP).TrimEnd('\') + '\FixDriveAccess_SelfTest_safe-regression_'
    if (-not $script:Fixture.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing cleanup outside the safe test fixture: $script:Fixture"
    }
    Remove-Item -LiteralPath $script:Fixture -Recurse -Force
}

Write-Host ("{0}/{1} safe regression checks passed on PowerShell {2}" -f ($script:Checks - $script:Failures.Count), $script:Checks, $PSVersionTable.PSVersion)
if ($script:Failures.Count -gt 0) {
    $script:Failures | ForEach-Object { Write-Host $_ -ForegroundColor Red }
    exit 1
}
exit 0

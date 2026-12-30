#Requires -Version 5.1
<#
.SYNOPSIS
    Fails when executable code contains a switch that deletes files or
    replaces permissions.
.DESCRIPTION
    Reads the parsed scripts, so it does not matter which line, variable or
    argument list a switch is in. Comments and messages written with Write-Log,
    Write-Host or Write-Banner may mention the switches.

    takeown /R and /D are allowed in two places only: the cleanup of the
    script's own %TEMP% folders in Test-AclEnforcement and Invoke-SelfTest.

    It reads the files only and runs nothing in them. A switch that is put
    together from pieces while the script runs is not recognised.
#>
[CmdletBinding()]
param(
    # Files to check. Default: every script that can change a drive.
    [string[]]$Path
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
if (-not $Path) {
    $Path = @(
        (Join-Path $repoRoot 'Fix-DriveAccess.ps1')
        (Join-Path $repoRoot 'Invoke-VerifiedRecovery.ps1')
    )
    $Path += @(Get-ChildItem -LiteralPath (Join-Path $repoRoot 'recovery') -Recurse -File |
        Where-Object { $_.Extension -in @('.ps1', '.psm1') } | ForEach-Object { $_.FullName })
}

# Never allowed: robocopy deletes, icacls replaces or removes entries.
$forbidden = '(?i)(?:^|[\s''"])(/MIR|/PURGE|/MOVE?|/reset|/remove(?::[gd])?|/deny|/setintegritylevel|/inheritance:[dr]|/grant:r)(?=$|[\s''",;])'
# Allowed only in the cleanup of the named variable in the named function.
$cleanupOnly = '(?i)(?:^|[\s''"])(/R|/D)(?=$|[\s''",;])'
$cleanupVariable = @{ 'Test-AclEnforcement' = 'probe'; 'Invoke-SelfTest' = 'root' }

function Get-Ancestor {
    param($Node, [type]$Type)
    $current = $Node.Parent
    while ($current -and $current -isnot $Type) { $current = $current.Parent }
    return $current
}

function Test-OwnTempCleanup {
    # takeown on a variable that is assigned once, from Join-Path $env:TEMP.
    param($Command)
    if (-not $Command -or $Command.GetCommandName() -ne 'Invoke-Native') { return $false }
    $function = Get-Ancestor $Command ([System.Management.Automation.Language.FunctionDefinitionAst])
    if (-not $function -or -not $cleanupVariable.ContainsKey($function.Name)) { return $false }
    $name = $cleanupVariable[$function.Name]
    $expected = "Invoke-Native -Exe 'takeown.exe' -Arguments @('/F', `$$name, '/R', '/D', 'Y', '/A') -Quiet -AlwaysRun"
    if ($Command.Extent.Text -ne $expected) { return $false }
    $assignments = @($function.FindAll({ param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.Extent.Text -eq "`$$name"
    }, $true))
    return ($assignments.Count -eq 1 -and $assignments[0].Right.Extent.Text -match '^Join-Path \$env:TEMP ')
}

$problems = 0
foreach ($file in $Path) {
    $full = (Resolve-Path -LiteralPath $file).ProviderPath
    $shown = $full
    if ($full.StartsWith($repoRoot)) { $shown = $full.Substring($repoRoot.Length + 1).Replace('\', '/') }
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($full, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
        $problems++
        Write-Host "::error file=${shown}::Could not be parsed, so its switches were not checked"
        continue
    }
    $strings = $ast.FindAll({ param($node)
        $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
        $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
    }, $true)
    foreach ($string in $strings) {
        $command = Get-Ancestor $string ([System.Management.Automation.Language.CommandAst])
        if ($command -and $command.GetCommandName() -in @('Write-Log', 'Write-Host', 'Write-Banner')) { continue }
        $found = $null
        if ($string.Value -match $forbidden) { $found = $Matches[1] }
        elseif ($string.Value -match $cleanupOnly) {
            $found = $Matches[1]
            if (Test-OwnTempCleanup $command) { $found = $null }
        }
        if ($found) {
            $problems++
            Write-Host "::error file=$shown,line=$($string.Extent.StartLineNumber)::Destructive switch in executable code: $found"
        }
    }
    Write-Host "Checked $shown"
}
if ($problems -gt 0) { exit 1 }
Write-Host 'No destructive switches in executable code.'
exit 0

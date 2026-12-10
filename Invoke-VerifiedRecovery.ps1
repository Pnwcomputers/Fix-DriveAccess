#Requires -Version 5.1
<#
.SYNOPSIS
    Opt-in, file-level resumable recovery for ordinary readable files.
.EXAMPLE
    .\Invoke-VerifiedRecovery.ps1 -Source E:\Users\Client -Destination F:\Recovered\CASE-101
.EXAMPLE
    .\Invoke-VerifiedRecovery.ps1 -Source E:\Users\Client -Destination F:\Recovered\CASE-101 -Resume
.EXAMPLE
    .\Invoke-VerifiedRecovery.ps1 -Source E:\Users\Client -Destination F:\Recovered\CASE-102 -RecordUnsupported
    Records links, EFS items and unreadable files in the manifest instead of
    failing, recovers the rest and exits 10 (Partial) when anything was skipped.
.NOTES
    Experimental. Does not bypass ACLs, decrypt EFS, or replace existing files.
    See docs/VERIFIED-RECOVERY.md for scope and outstanding bench validation.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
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
$ErrorActionPreference = 'Stop'
if (-not $PSCmdlet.ShouldProcess($Destination, 'Recover readable files with SHA-256 verification; never overwrite')) { exit 40 }
try {
    Import-Module (Join-Path $PSScriptRoot 'recovery\PNWC.VerifiedRecovery.psm1') -Force
    $result = Invoke-PnwcVerifiedRecovery -Source $Source -Destination $Destination -Resume:$Resume -MaxFiles $MaxFiles -MaxDepth $MaxDepth -CaseRoot $CaseRoot -CaseId $CaseId -RecordUnsupported:$RecordUnsupported -Confirm:$false
    $result
    if ($result.Excluded -gt 0) { Write-Warning ("{0} item(s) were recorded as unsupported or unreadable and were NOT recovered. Review {1}." -f $result.Excluded, $result.ManifestPath) }
    exit $result.ExitCode
} catch { Write-Error $_ -ErrorAction Continue; exit 20 }

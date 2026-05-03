# Example: dry-run on the system disk.
# Shows the plan PartitionPilot would propose, changes nothing.
#
# Usage:
#   1. Place this file next to Invoke-PartitionPilot.ps1
#      (or change $script below to the absolute path).
#   2. Run from any PowerShell window.

$script = Join-Path $PSScriptRoot '..\src\Invoke-PartitionPilot.ps1'
if (-not (Test-Path $script)) {
    $script = Join-Path $PSScriptRoot 'Invoke-PartitionPilot.ps1'
}
if (-not (Test-Path $script)) {
    Write-Error "Cannot find Invoke-PartitionPilot.ps1 next to or above this file."
    exit 1
}

& $script -DryRun

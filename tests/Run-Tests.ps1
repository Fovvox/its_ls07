#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('All', 'Windows', 'Cisco', 'EntryPoint')]
    [string]$Suite = 'All'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$groups = [ordered]@{
    EntryPoint = @('EntryPoint.Tests.ps1')
    Windows = @('Windows.Host.Tests.ps1', 'Windows.Storage.Tests.ps1',
        'Windows.Guests.Tests.ps1', 'Windows.Verification.Tests.ps1')
    Cisco = @('Cisco.Host.Tests.ps1', 'Cisco.Protocol.Tests.ps1', 'Cisco.Safety.Tests.ps1')
}
$runner = Join-Path $PSHOME 'pwsh'
if (-not (Test-Path -LiteralPath $runner)) { throw 'Run these local mock/fixture tests using Linux pwsh.' }
$selected = $(if ($Suite -eq 'All') { @($groups.Keys) } else { @($Suite) })
foreach ($group in $selected) {
    foreach ($name in $groups[$group]) {
        Write-Host "`n--- $name ---"
        & $runner -NoLogo -NoProfile -File (Join-Path $PSScriptRoot $name)
        if ($LASTEXITCODE -ne 0) { throw "Test suite '$name' failed (exit $LASTEXITCODE)." }
    }
}
Write-Host "`nAll selected suites passed."

#Requires -Version 5.1

function Get-ExistingLabRouter {
    if ($RouterVMName) {
        $router = Get-LabVM $RouterVMName
        if (-not $router) { throw "Existing router VM '$RouterVMName' was not found. No router will be created." }
    }
    else {
        $routers = @(Get-VM | Where-Object { $_.Name -in @('CSR1', 'UbuntuRouter') })
        if ($routers.Count -ne 1) { throw 'Specify -RouterVMName with the exact existing Hyper-V router VM name.' }
        $router = $routers[0]
    }
    if ($router.Name -in $script:Definitions.Name) { throw 'RouterVMName must not name one of the four Windows lab guests.' }
    return $router
}

function Assert-LabVerificationPlan {
    $router = Get-ExistingLabRouter
    if ($router.State -ne 'Running') { throw "Router '$($router.Name)' must be Running." }
    foreach ($definition in $script:Definitions) {
        $vm = Get-LabVM $definition.Name
        if (-not $vm) { throw "Missing VM '$($definition.Name)'." }
        Assert-LabVMConfiguration $definition $vm
        if ($vm.State -ne 'Running') { throw "VM '$($vm.Name)' must be Running; CheckOnly never starts it." }
    }
    Write-Host 'Verification inventory is ready. This preflight did not run pings or create a report.'
}

function Invoke-LabVerification {
    Assert-LabVerificationPlan
    $router = Get-ExistingLabRouter
    if ($router.State -ne 'Running') { throw "Existing router '$($router.Name)' must be Running for verification." }
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($definition in $script:Definitions) {
        $vm = Get-LabVM $definition.Name
        if (-not $vm) { throw "Missing VM '$($definition.Name)'." }
        Assert-LabVMConfiguration $definition $vm
        $checkpointSettings = -not $vm.AutomaticCheckpointsEnabled -and
            ([string]$vm.SnapshotFileLocation).TrimEnd('\') -ieq $script:SnapshotRoot
        $rows.Add([pscustomobject]@{
            Source = $definition.Name; Target = 'Hyper-V'; Check = 'Checkpoint settings'
            Success = $checkpointSettings; Details = $vm.SnapshotFileLocation
        })
        $result = Invoke-LabGuest $definition Verify
        foreach ($check in $result.Checks.PSObject.Properties) {
            $rows.Add([pscustomobject]@{
                Source = $definition.Name; Target = $definition.IP; Check = $check.Name
                Success = [bool]$check.Value; Details = ''
            })
        }
        foreach ($ping in $result.Pings) {
            $rows.Add([pscustomobject]@{
                Source = $definition.Name; Target = $ping.Target; Check = 'Ping'
                Success = [bool]$ping.Success; Details = '2 ICMP echo requests'
            })
        }
    }
    foreach ($definition in $script:Definitions) {
        $rows.Add([pscustomobject]@{
            Source = "$($router.Name) ($($definition.Gateway))"; Target = $definition.IP
            Check = 'Router-origin ping (manual)'
            Success = $(if ($RouterTestsPassed) { $true } else { $null })
            Details = $(if ($RouterTestsPassed) { 'Confirmed by user' } else { 'Run ping from the router; NOT automatically tested' })
        })
    }
    if (-not (Test-Path -LiteralPath 'C:\Temp')) { New-Item -Path 'C:\Temp' -ItemType Directory | Out-Null }
    $report = Join-Path 'C:\Temp' ("LS07-Pruefprotokoll-{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss-ffff'))
    $rows | Export-Csv -LiteralPath $report -NoTypeInformation -Encoding UTF8 -NoClobber
    $rows | Format-Table Source, Target, Check, Success -AutoSize | Out-Host
    Write-Host "Inspection report: $report"
    $failed = @($rows | Where-Object { $null -ne $_.Success -and -not $_.Success })
    if ($failed.Count -gt 0) { throw "$($failed.Count) lab checks failed. See '$report'. No finalization was performed." }
    if (-not $RouterTestsPassed) {
        Write-Warning 'Windows checks passed; the four router-origin pings are still UNVERIFIED. Complete them before Finalize.'
    }
    return $report
}

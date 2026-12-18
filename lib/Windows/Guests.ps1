#Requires -Version 5.1

function Assert-LabGuestPlan {
    param($Definition, $Inspection)
    if ($Inspection.DomainJoined) { throw "Guest '$($Definition.Name)' is domain-joined; configuration is blocked." }
    if ($Inspection.PendingName -ine $Inspection.CurrentName -and
        $Inspection.PendingName -ine $Definition.Name) {
        throw "Guest '$($Definition.Name)' has a different pending hostname '$($Inspection.PendingName)'. Resolve it before continuing."
    }
    if (@($Inspection.StaticConflicts).Count -gt 0 -and -not $AllowAddressChanges) {
        throw "Guest '$($Definition.Name)' has conflicting static settings: $($Inspection.StaticConflicts -join ', '). Inspect them first; use -AllowAddressChanges only to approve replacing them."
    }
}

function Get-LabGuestCredential {
    param($Definition)
    if ($Definition.User -eq 'Administrator') {
        if (-not $script:ServerCredential) {
            $script:ServerCredential = Get-Credential -UserName Administrator -Message 'Existing lab SERVER password (not the VDI password)'
        }
        if (-not $script:ServerCredential) { throw 'Server credentials cancelled.' }
        return $script:ServerCredential
    }
    if (-not $script:WorkstationCredential) {
        $script:WorkstationCredential = Get-Credential -UserName Admin -Message 'Existing lab WORKSTATION password (not the VDI password)'
    }
    if (-not $script:WorkstationCredential) { throw 'Workstation credentials cancelled.' }
    return $script:WorkstationCredential
}

function New-LabGuestSession {
    param($VM, [PSCredential]$Credential)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        try { return New-PSSession -VMId $VM.Id -Credential $Credential }
        catch [System.Management.Automation.Remoting.PSRemotingTransportException] {
            if ($timer.Elapsed.TotalSeconds -ge 300) { throw }
            Write-Warning "PowerShell Direct for '$($VM.Name)' not ready: $($_.Exception.Message). Retrying; limit 300 seconds."
            Start-Sleep -Seconds 5
        }
    } while ($true)
}

function Invoke-LabGuest {
    param($Definition, [ValidateSet('Configure', 'Verify', 'Inspect')][string]$Mode)
    $vm = Get-LabVM $Definition.Name
    if (-not $vm -or $vm.State -ne 'Running') {
        throw "VM '$($Definition.Name)' must exist and be Running."
    }
    Assert-LabVMConfiguration $Definition $vm
    $session = New-LabGuestSession $vm (Get-LabGuestCredential $Definition)
    try {
        $mac = (Get-VMNetworkAdapter -VM $vm).MacAddress -replace '[-:]', ''
        if ($mac -notmatch '^[0-9A-Fa-f]{12}$' -or $mac -eq '000000000000') {
            throw "No valid assigned MAC address for '$($vm.Name)'."
        }
        Invoke-Command -Session $session -ScriptBlock $script:GuestOperation `
            -ArgumentList $Mode, $Definition, $mac, ([bool]$AllowAddressChanges)
    }
    finally { Remove-PSSession -Session $session }
}

function Invoke-GuestSetup {
    param([switch]$InspectOnly)
    foreach ($definition in $script:Definitions) {
        $vm = Get-LabVM $definition.Name
        if (-not $vm) { throw "Missing VM '$($definition.Name)'. Run -Target Windows -Phase Host first." }
        Assert-LabVMConfiguration $definition $vm
        if ($vm.State -notin @('Off', 'Running')) { throw "VM '$($vm.Name)' must be Off or Running; its state was preserved." }
        if ($InspectOnly -and $vm.State -ne 'Running') {
            throw "Start '$($vm.Name)' manually before Guests -CheckOnly. No VM was started by this check."
        }
    }
    if (-not $InspectOnly -and -not $script:CommandContext.ShouldContinue(
            'Reconfigure only DC-Berlin, DC-Muenchen, WKS-B and WKS-M as specified? Domain-joined guests are refused. Guests needing a hostname change will shut down normally and restart; save their work first.',
            'Confirm Windows guest changes')) {
        throw 'Guest configuration cancelled.'
    }
    foreach ($definition in $script:Definitions) {
        $vm = Get-LabVM $definition.Name
        if ($vm.State -eq 'Off') { Start-VM -VM $vm | Out-Null }
    }
    $plans = @(foreach ($definition in $script:Definitions) {
        $inspection = Invoke-LabGuest $definition Inspect
        Assert-LabGuestPlan $definition $inspection
        [pscustomobject]@{ Definition = $definition; Inspection = $inspection }
    })
    foreach ($plan in $plans) {
        $definition = $plan.Definition
        $changes = @($plan.Inspection.Checks.PSObject.Properties | Where-Object { -not $_.Value })
        if ($changes.Count -eq 0) {
            Write-Host "Guest '$($definition.Name)' already complies; no settings, reboot or checkpoint needed."
            continue
        }
        Write-Host "Guest '$($definition.Name)' needs: $($changes.Name -join ', ')."
        $vm = Get-LabVM $definition.Name
        Assert-LS07CheckpointSpace $vm
        if ($InspectOnly) { continue }
        New-LS07SafetyCheckpoint -VM $vm -Reason Guests | Out-Null
        Assert-LabGuestPlan $definition (Invoke-LabGuest $definition Inspect)
        $result = Invoke-LabGuest $definition Configure
        if ($result.RebootRequired) {
            Stop-VM -VM $vm -Confirm:$false
            if ((Get-LabVM $vm.Name).State -ne 'Off') {
                throw "Guest '$($vm.Name)' did not shut down normally. No forced power-off will be used."
            }
            Start-VM -VM $vm | Out-Null
        }
    }
    if ($InspectOnly) {
        Write-Host 'Guest preflight complete. No guest settings, checkpoints, pings or files were changed.'
        return
    }
    Write-Host 'Guest configuration applied. Start your existing router, then run -Target Windows -Phase Verify.'
}

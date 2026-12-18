#Requires -Version 5.1

function Assert-LabFinalizationPlan {
    if (-not $RouterTestsPassed) {
        throw 'Confirm the separate router tests using -RouterTestsPassed before finalization.'
    }
    $router = Get-ExistingLabRouter
    foreach ($name in @($script:Definitions.Name) + @($router.Name)) {
        if (Get-VMSnapshot -VMName $name | Where-Object Name -EQ '1-Nach Inbetriebnahme') {
            throw "Final checkpoint already exists on '$name'. Inspect it manually; it will not be overwritten or treated as a fresh checkpoint."
        }
        $vm = Get-LabVM $name
        if (-not $vm) { throw "Missing VM '$name'." }
        Assert-LS07CheckpointSpace $vm
    }
    Assert-LabVerificationPlan
}

function Invoke-LabFinalization {
    if (-not $RouterTestsPassed) {
        throw 'Run the four router-origin pings in the PDF, then explicitly supply -RouterTestsPassed. They cannot be tested through Windows PowerShell Direct.'
    }
    Assert-LabFinalizationPlan
    $router = Get-ExistingLabRouter
    $names = @($script:Definitions.Name) + @($router.Name)
    foreach ($name in $names) {
        if (Get-VMSnapshot -VMName $name | Where-Object Name -EQ '1-Nach Inbetriebnahme') {
            throw "Final checkpoint already exists on '$name'. Inspect it manually; it will not be overwritten or treated as a fresh checkpoint."
        }
    }
    Invoke-LabVerification | Out-Null
    if (-not $script:CommandContext.ShouldContinue(
            'Windows checks passed. Save work in the lab VMs. They will shut down normally for offline final checkpoints, then start again. The router must be shut down manually when prompted.',
            'Confirm final checkpoints')) {
        throw 'Finalization cancelled. Nothing was stopped.'
    }
    foreach ($name in $names) {
        $vm = Get-LabVM $name
        if ($name -eq $router.Name) {
            Read-Host "Make only router '$name' Off, then press Enter. Prefer a normal shutdown. For Cisco CSR1, first verify its saved startup configuration; if guest shutdown is unavailable, explicitly turn off ONLY CSR1 in Hyper-V Manager as described in README-LS07.md. Never power off the VDI" | Out-Null
            if ((Get-LabVM $name).State -ne 'Off') {
                throw "Router '$name' is not Off. No forced shutdown will be used; its final checkpoint was NOT created."
            }
        }
        else {
            Stop-VM -VM $vm -Confirm:$false
            if ((Get-LabVM $name).State -ne 'Off') {
                throw "'$name' did not shut down normally. No forced shutdown will be used."
            }
        }
        try { Checkpoint-VM -VMName $name -SnapshotName '1-Nach Inbetriebnahme' }
        finally {
            if ((Get-LabVM $name).State -eq 'Off') { Start-VM -Name $name | Out-Null }
        }
    }
    foreach ($name in $names) {
        if (@(Get-VMSnapshot -VMName $name | Where-Object Name -EQ '1-Nach Inbetriebnahme').Count -ne 1) {
            throw "Final checkpoint verification failed for '$name'; cleanup was not performed."
        }
    }
    if ($RemoveInitialCheckpoints) {
        foreach ($name in $script:Definitions.Name) {
            Get-VMSnapshot -VMName $name | Where-Object { $_.Name -in @('Ausgangszustand', 'Anfangszustand') } |
                Remove-VMSnapshot -Confirm:$false
        }
    }
    if ($CleanupArchives) {
        foreach ($archive in @($script:Definitions.Archive | Select-Object -Unique)) {
            $path = Join-Path 'C:\Temp' $archive
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path }
        }
    }
    if (@(Get-VM | Where-Object { $_.Name -in $names -and $_.State -ne 'Running' }).Count -gt 0) {
        throw 'Not every lab VM is Running after finalization. Check Hyper-V Manager.'
    }
    Write-Host 'Final checkpoints created and all five VMs started. Review/sign the PDF inspection sheet.'
    if (-not $RemoveInitialCheckpoints -or -not $CleanupArchives) {
        Write-Warning 'Initial checkpoints and/or template ZIPs were preserved. The PDF requests their removal; cleanup is opt-in to protect existing work.'
    }
}

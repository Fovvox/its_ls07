#Requires -Version 5.1

function Invoke-LS07Exclusive {
    param([scriptblock]$Action)
    $mutex = [Threading.Mutex]::new($false, 'Global\LS07-LabSetup')
    $owned = $false
    try {
        try { $owned = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] {
            $owned = $true
            throw 'A previous LS07 process was interrupted. Inspect its changes/checkpoints and run -CheckOnly before retrying.'
        }
        if (-not $owned) { throw 'Another LS07 setup/verification process is running. Wait for it to finish; do not run the scripts concurrently.' }
        & $Action
    }
    finally {
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Assert-LS07CheckpointSpace {
    param($VM)
    $required = @{}
    $snapshotPath = [string]$VM.SnapshotFileLocation
    if ($snapshotPath -notmatch '^(?<drive>[A-Za-z]):[\\/]') {
        throw "Cannot safely estimate checkpoint space for '$($VM.Name)': a local snapshot path is required."
    }
    $snapshotDrive = $Matches.drive.ToUpperInvariant()
    $memory = 0L
    if ($VM.State -eq 'Running') {
        $memory = [long][math]::Max([long]$VM.MemoryAssigned, [long]$VM.MemoryStartup)
    }
    $required[$snapshotDrive] = 1GB + $memory
    $diskDrives = @(foreach ($disk in @(Get-VMHardDiskDrive -VM $VM)) {
        if ($disk.Path -notmatch '^(?<drive>[A-Za-z]):[\\/]') {
            throw "Cannot safely estimate checkpoint space for disk '$($disk.Path)'."
        }
        $Matches.drive.ToUpperInvariant()
    })
    foreach ($drive in @($diskDrives | Select-Object -Unique)) {
        if (-not $required.ContainsKey($drive)) { $required[$drive] = 0L }
        $required[$drive] += 1GB
    }
    foreach ($drive in $required.Keys) {
        if ((Get-Volume -DriveLetter $drive).SizeRemaining -lt $required[$drive]) {
            throw "Insufficient checkpoint space on ${drive}: for '$($VM.Name)'. Need at least $([math]::Ceiling($required[$drive] / 1MB)) MiB free. No configuration change was made."
        }
    }
}

function New-LS07SafetyCheckpoint {
    param($VM, [ValidateSet('Guests', 'Cisco')][string]$Reason)
    Assert-LS07CheckpointSpace $VM
    $name = 'LS07-Before-{0}-{1}-{2}' -f $Reason, (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N').Substring(0, 8))
    Checkpoint-VM -VM $VM -SnapshotName $name
    $created = @(Get-VMSnapshot -VMName $VM.Name | Where-Object Name -EQ $name)
    if ($created.Count -ne 1) { throw "Cannot confirm backup checkpoint '$name'. Configuration is blocked." }
    Write-Host "Pre-change checkpoint created for '$($VM.Name)': $name"
    return $name
}

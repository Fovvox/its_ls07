#Requires -Version 5.1

function Assert-CiscoVM {
    param($VM)
    if (-not $VM) { throw 'CSR1 does not exist. Run -Target Cisco -Phase Host first.' }
    $adapters = @(Get-VMNetworkAdapter -VM $VM)
    $disks = @(Get-VMHardDiskDrive -VM $VM)
    if ($VM.Generation -ne 1 -or $VM.MemoryStartup -ne 2500MB -or
        $VM.DynamicMemoryEnabled -or $adapters.Count -ne 2 -or $disks.Count -ne 1) {
        throw 'Existing CSR1 has conflicting generation/RAM/NIC/disk settings. It will not be rebuilt or rewired.'
    }
    foreach ($link in $script:Links) {
        if (@($adapters | Where-Object SwitchName -EQ $link.Switch).Count -ne 1) {
            throw "CSR1 needs exactly one NIC on '$($link.Switch)'. Existing connections were preserved."
        }
        $switches = @(Get-VMSwitch | Where-Object Name -EQ $link.Switch)
        if ($switches.Count -ne 1 -or $switches[0].SwitchType -ne 'Private') {
            throw "'$($link.Switch)' must be a unique private switch."
        }
    }
    $base = Get-VHD -Path $disks[0].Path
    while ($base.ParentPath) { $base = Get-VHD -Path $base.ParentPath }
    if ($base.Path -ine $script:CiscoDisk) {
        throw "CSR1 has another base disk '$($base.Path)'; it will not be replaced."
    }
}

function Assert-CiscoHostPlan {
    if ((Get-Volume -DriveLetter D).FileSystem -ne 'NTFS') {
        throw 'Prepare the NTFS D: lab volume with Configure-LS07.ps1 -Target Windows -Phase Host first.'
    }
    $vm = Get-LS07VMByName CSR1
    if ($vm) {
        Assert-CiscoVM $vm
        if ($vm.State -notin @('Off', 'Running')) { throw "CSR1 state '$($vm.State)' was preserved; use Off or Running." }
        $port = Get-VMComPort -VM $vm -Number 1
        if ($port.Path -and $port.Path -ine $script:PipePath) {
            throw "Existing COM1 uses '$($port.Path)'. Preserve it by using the matching -PipeName, or review/change the port manually while CSR1 is Off."
        }
        if ($vm.State -ne 'Off' -and ($port.Path -ine $script:PipePath -or
                $vm.AutomaticCheckpointsEnabled -or
                ([string]$vm.SnapshotFileLocation).TrimEnd('\') -ine $script:CiscoSnapshots)) {
            throw 'CSR1 must be Off before its COM/checkpoint settings can be changed. Save its configuration first; no shutdown was attempted.'
        }
    }
    foreach ($other in @(Get-VM | Where-Object { $_.Generation -eq 1 -and $_.Name -ne 'CSR1' })) {
        if (Get-VMComPort -VM $other | Where-Object Path -EQ $script:PipePath) {
            throw "Named pipe '$script:PipePath' is already assigned to '$($other.Name)'. No port was reassigned."
        }
    }
    foreach ($link in $script:Links) {
        $switches = @(Get-VMSwitch | Where-Object Name -EQ $link.Switch)
        if ($switches.Count -gt 1 -or ($switches.Count -eq 1 -and $switches[0].SwitchType -ne 'Private')) {
            throw "'$($link.Switch)' is not uniquely private; it will not be replaced."
        }
    }
    if (-not $vm) { Assert-LS07DiskAvailable $script:CiscoDisk }
    Write-Host 'Cisco host inventory preflight passed. No VM, switch, disk or COM port was changed. Missing template/share access is checked during copying, before VM creation.'
}

function Invoke-CiscoHostSetup {
    Assert-CiscoHostPlan
    $vm = Get-LS07VMByName CSR1
    foreach ($link in $script:Links) {
        if (-not (Get-VMSwitch | Where-Object Name -EQ $link.Switch)) {
            New-VMSwitch -Name $link.Switch -SwitchType Private | Out-Null
        }
    }
    if (-not $vm) {
        foreach ($path in @('C:\Temp', 'D:\VMs\CSR1')) {
            if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -ItemType Directory | Out-Null }
        }
        if (-not (Test-Path -LiteralPath $script:CiscoDisk) -and -not $script:ShareCredential) {
            $script:ShareCredential = Get-Credential -UserName 'virtasia\azubi' -Message 'Labor share credentials'
            if (-not $script:ShareCredential) { throw 'Share credentials cancelled.' }
        }
        Copy-LS07TemplateDisk -ArchiveName 'csr1.zip' -Destination $script:CiscoDisk -Credential $script:ShareCredential
        $vm = New-VM -Name CSR1 -Generation 1 -Path 'D:\VMs' -MemoryStartupBytes 2500MB `
            -VHDPath $script:CiscoDisk -SwitchName vSwitchBerlin
        $first = @(Get-VMNetworkAdapter -VM $vm)
        if ($first.Count -ne 1) { throw 'Unexpected NIC count on the new CSR1; inspect Hyper-V before continuing.' }
        Rename-VMNetworkAdapter -VMName CSR1 -Name $first[0].Name -NewName Berlin
        Add-VMNetworkAdapter -VMName CSR1 -Name Muenchen -SwitchName vSwitchMuenchen
        Set-VMMemory -VM $vm -DynamicMemoryEnabled $false
    }
    $port = Get-VMComPort -VM $vm -Number 1
    $needsSettings = $port.Path -ine $script:PipePath -or $vm.AutomaticCheckpointsEnabled -or
        ([string]$vm.SnapshotFileLocation).TrimEnd('\') -ine $script:CiscoSnapshots
    if ($needsSettings) {
        if ($vm.State -ne 'Off') {
            throw 'CSR1 must be Off to update COM1/checkpoint settings. Save IOS configuration and shut down only CSR1; never stop the VDI.'
        }
        Set-VMComPort -VM $vm -Number 1 -Path $script:PipePath
        Set-VM -VM $vm -AutomaticCheckpointsEnabled $false -SnapshotFileLocation $script:CiscoSnapshots
    }
    if ($vm.State -eq 'Off') { Start-VM -VM $vm | Out-Null }
    Write-Host "CSR1 prepared: Gen1, 2500 MiB static, Berlin + Muenchen, COM1 $script:PipePath."
    Write-Host 'Complete the one-time platform console serial / save / reload steps in README-LS07.md, then run -Target Cisco -Phase Configure.'
}

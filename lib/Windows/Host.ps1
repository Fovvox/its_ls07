#Requires -Version 5.1

function Get-LabVM {
    param([string]$Name)
    Get-LS07VMByName -Name $Name
}

function Get-LabDiskPath {
    param($Definition)
    Join-Path (Join-Path $script:VMRoot $Definition.Name) ($Definition.Name + '.vhdx')
}

function Assert-LabVMConfiguration {
    param($Definition, $VM)
    $adapters = @(Get-VMNetworkAdapter -VM $VM)
    $disks = @(Get-VMHardDiskDrive -VM $VM)
    if ($VM.Generation -ne 1 -or $VM.MemoryStartup -ne $Definition.Memory -or
        $VM.DynamicMemoryEnabled -or $adapters.Count -ne 1 -or
        $adapters[0].SwitchName -ne $Definition.Switch -or $disks.Count -ne 1) {
        throw "VM '$($Definition.Name)' has unexpected generation/RAM/NIC/disk settings. Existing work was preserved; inspect it manually."
    }
    $baseDisk = Get-VHD -Path $disks[0].Path
    while ($baseDisk.ParentPath) { $baseDisk = Get-VHD -Path $baseDisk.ParentPath }
    if ($baseDisk.Path -ine (Get-LabDiskPath $Definition)) {
        throw "VM '$($Definition.Name)' uses an unexpected base disk '$($baseDisk.Path)'. It will not be replaced."
    }
}

function Copy-LabTemplateDisk {
    param($Definition)
    $destination = Get-LabDiskPath $Definition
    if (-not (Test-Path -LiteralPath $destination) -and -not $script:ShareCredential) {
        $script:ShareCredential = Get-Credential -UserName 'virtasia\azubi' -Message 'Labor share credentials'
        if (-not $script:ShareCredential) { throw 'Share credentials cancelled.' }
    }
    Copy-LS07TemplateDisk -ArchiveName $Definition.Archive -Destination $destination `
        -Credential $script:ShareCredential -ShareRoot $script:ShareRoot
}

function Assert-LabHostPlan {
    Initialize-LabStorage -InspectOnly
    foreach ($name in @('vSwitchBerlin', 'vSwitchMuenchen')) {
        $switches = @(Get-VMSwitch | Where-Object Name -EQ $name)
        if ($switches.Count -gt 1 -or ($switches.Count -eq 1 -and $switches[0].SwitchType -ne 'Private')) {
            throw "Switch '$name' conflicts with the lab. No host configuration was changed."
        }
    }
    foreach ($definition in $script:Definitions) {
        $vm = Get-LabVM $definition.Name
        if (-not $vm) {
            Assert-LS07DiskAvailable (Get-LabDiskPath $definition)
            Write-Host "Missing VM '$($definition.Name)' would be created; template/share access will be checked before its creation."
            continue
        }
        Assert-LabVMConfiguration $definition $vm
        if ($vm.State -notin @('Off', 'Running')) { throw "VM '$($vm.Name)' must be Off or Running; state '$($vm.State)' was preserved." }
        if ($vm.State -ne 'Off' -and ($vm.AutomaticCheckpointsEnabled -or
                ([string]$vm.SnapshotFileLocation).TrimEnd('\') -ine $script:SnapshotRoot)) {
            throw "Shut down '$($vm.Name)' normally before changing its checkpoint settings."
        }
    }
    Write-Host 'Host inventory preflight passed. No files, disks, switches or VMs were changed.'
}

function Invoke-HostSetup {
    Assert-LabHostPlan
    Initialize-LabStorage
    foreach ($path in @('C:\Temp', $script:VMRoot, 'D:\VMs\UbuntuRouter', 'D:\VMs\CSR1') +
        @($script:Definitions | ForEach-Object { Join-Path $script:VMRoot $_.Name })) {
        if (-not (Test-Path -LiteralPath $path)) {
            New-Item -Path $path -ItemType Directory | Out-Null
        }
    }
    foreach ($name in @('vSwitchBerlin', 'vSwitchMuenchen')) {
        $switches = @(Get-VMSwitch | Where-Object Name -EQ $name)
        if ($switches.Count -gt 0) {
            if ($switches.Count -ne 1 -or $switches[0].SwitchType -ne 'Private') {
                throw "Switch '$name' exists but is not uniquely private. No switch was replaced."
            }
        }
        else { New-VMSwitch -Name $name -SwitchType Private | Out-Null }
    }
    Set-VMHost -VirtualHardDiskPath $script:VMRoot -VirtualMachinePath $script:VMRoot
    foreach ($definition in $script:Definitions) {
        $vm = Get-LabVM $definition.Name
        if ($vm) {
            Assert-LabVMConfiguration $definition $vm
            if ($vm.AutomaticCheckpointsEnabled -or
                ([string]$vm.SnapshotFileLocation).TrimEnd('\') -ine $script:SnapshotRoot) {
                if ($vm.State -ne 'Off') {
                    throw "Shut down '$($vm.Name)' normally before changing its checkpoint settings."
                }
                Set-VM -VM $vm -AutomaticCheckpointsEnabled $false -SnapshotFileLocation $script:SnapshotRoot
            }
            Write-Host "Existing VM preserved: $($vm.Name); no replacement disk or initial checkpoint created."
            continue
        }
        Copy-LabTemplateDisk $definition
        $vm = New-VM -Name $definition.Name -Path $script:VMRoot -Generation 1 `
            -MemoryStartupBytes $definition.Memory -SwitchName $definition.Switch `
            -VHDPath (Get-LabDiskPath $definition)
        Set-VMMemory -VM $vm -DynamicMemoryEnabled $false
        Set-VM -VM $vm -AutomaticCheckpointsEnabled $false -SnapshotFileLocation $script:SnapshotRoot
        Checkpoint-VM -VM $vm -SnapshotName 'Ausgangszustand'
    }
    Write-Host 'Host setup complete. Existing router was not changed. Continue with -Target Windows -Phase Guests.'
}

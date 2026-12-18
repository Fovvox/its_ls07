#Requires -Version 5.1
param([string]$ScriptPath = (Join-Path $PSScriptRoot '../Configure-LS07.ps1'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. $ScriptPath -Target Windows
. (Join-Path $PSScriptRoot 'Support.ps1')


$script:Passed = 0
New-TestSandbox
try {
    Test-Case 'all phases support non-mutating WhatIf, without credentials or Windows' {
        function Get-Credential { throw 'WhatIf must not request credentials' }
        function New-Item { throw 'WhatIf must not write files' }
        function Import-Module { throw 'WhatIf must not import Windows modules' }
        foreach ($phaseName in @('User', 'Host', 'Guests', 'Verify', 'Finalize')) {
            $preview = & $ScriptPath -Target Windows -Phase $phaseName -WhatIf 6>&1 | Out-String
            Assert-True ($preview -like "*What if: LS07 phase '$phaseName'*") "Missing preview for $phaseName"
        }
    }

    Test-Case 'irrelevant destructive flags are rejected before operations' {
        Assert-Throws { & $ScriptPath -Target Windows -Phase Guests -InitializeLabDisk -WhatIf } '*only valid*Host*'
        Assert-Throws { & $ScriptPath -Target Windows -Phase Host -CleanupArchives -WhatIf } '*only valid*Finalize*'
    }

    Test-Case 'L: mapped to an unrelated share is never disconnected' {
        function Get-SmbMapping { [pscustomobject]@{ LocalPath = 'L:'; RemotePath = '\\other\work' } }
        function New-PSDrive { throw 'Existing mapping must not be replaced' }
        Assert-Throws { Invoke-UserSetup } '*L: already maps elsewhere*'
    }

    Test-Case 'existing switch of the wrong type is refused, not recreated' {
        function Initialize-LabStorage {}
        function Test-Path { $true }
        function Get-VMSwitch { [pscustomobject]@{ Name = 'vSwitchBerlin'; SwitchType = 'External' } }
        function New-VMSwitch { throw 'Must not replace an existing switch' }
        function Set-VMHost { throw 'Must stop before further configuration' }
        Assert-Throws { Invoke-HostSetup } '*conflicts with the lab*'
    }

    Test-Case 'a checkpoint differencing chain resolves to the intended original disk' {
        $definition = $script:Definitions[0]
        $vm = New-TestVM $definition
        function Get-VMNetworkAdapter { [pscustomobject]@{ SwitchName = 'vSwitchBerlin' } }
        function Get-VMHardDiskDrive { [pscustomobject]@{ Path = 'D:\VMs\DC-Berlin\current.avhdx' } }
        function Get-VHD {
            param($Path)
            if ($Path -like '*.avhdx') {
                [pscustomobject]@{ Path = $Path; ParentPath = Get-LabDiskPath $script:Definitions[0] }
            }
            else { [pscustomobject]@{ Path = $Path; ParentPath = '' } }
        }
        Assert-LabVMConfiguration $definition $vm
    }

    Test-Case 'a VM attached to another base disk is refused, not rewired' {
        $definition = $script:Definitions[0]
        $vm = New-TestVM $definition
        function Get-VMNetworkAdapter { [pscustomobject]@{ SwitchName = 'vSwitchBerlin' } }
        function Get-VMHardDiskDrive { [pscustomobject]@{ Path = 'D:\unrelated.vhdx' } }
        function Get-VHD { param($Path) [pscustomobject]@{ Path = $Path; ParentPath = '' } }
        Assert-Throws { Assert-LabVMConfiguration $definition $vm } '*unexpected base disk*'
    }

    Test-Case 'an incompatible VM is refused before its disks are examined' {
        $definition = $script:Definitions[0]
        $vm = New-TestVM $definition
        $vm.Generation = 2
        function Get-VMNetworkAdapter { [pscustomobject]@{ SwitchName = 'vSwitchBerlin' } }
        function Get-VMHardDiskDrive { [pscustomobject]@{ Path = 'untouched' } }
        function Get-VHD { throw 'Must reject hardware mismatch first' }
        Assert-Throws { Assert-LabVMConfiguration $definition $vm } '*unexpected generation/RAM/NIC/disk*'
    }

    Test-Case 'matching existing VMs are not rebuilt, stopped or checkpointed' {
        function Initialize-LabStorage {}
        function Test-Path { $true }
        function Get-VMSwitch {
            [pscustomobject]@{ Name = 'vSwitchBerlin'; SwitchType = 'Private' }
            [pscustomobject]@{ Name = 'vSwitchMuenchen'; SwitchType = 'Private' }
        }
        function Set-VMHost {}
        function Get-VM { $script:Definitions | ForEach-Object { New-TestVM $_ } }
        function Get-VMNetworkAdapter {
            param($VM)
            [pscustomobject]@{ SwitchName = ($script:Definitions | Where-Object Name -EQ $VM.Name).Switch }
        }
        function Get-VMHardDiskDrive {
            param($VM)
            [pscustomobject]@{ Path = Get-LabDiskPath ($script:Definitions | Where-Object Name -EQ $VM.Name) }
        }
        function Get-VHD { param($Path) [pscustomobject]@{ Path = $Path; ParentPath = '' } }
        function New-VM { throw 'Must not recreate existing VMs' }
        function Stop-VM { throw 'Must not stop existing VMs during Host' }
        function Checkpoint-VM { throw 'Must not pretend an existing VM is a fresh baseline' }
        function Copy-LabTemplateDisk { throw 'Must not copy replacement disks for existing VMs' }
        Invoke-HostSetup
    }

    Test-Case 'Host creates only the four missing Windows VMs and leaves them off' {
        $script:Created = [Collections.Generic.List[object]]::new()
        $script:InitialCheckpoints = [Collections.Generic.List[string]]::new()
        function Initialize-LabStorage {}
        function Test-Path { $true }
        function Get-VMSwitch {
            [pscustomobject]@{ Name = 'vSwitchBerlin'; SwitchType = 'Private' }
            [pscustomobject]@{ Name = 'vSwitchMuenchen'; SwitchType = 'Private' }
        }
        function Set-VMHost {}
        function Get-VM {}
        function Get-VHD { param($Path) [pscustomobject]@{ Path = $Path; ParentPath = '' } }
        function Copy-LabTemplateDisk {}
        function New-VM {
            param($Name, $Path, $Generation, $MemoryStartupBytes, $SwitchName, $VHDPath)
            $script:Created.Add([pscustomobject]@{
                Name = $Name; Generation = $Generation; Memory = $MemoryStartupBytes
                Switch = $SwitchName; Disk = $VHDPath
            })
            New-TestVM ($script:Definitions | Where-Object Name -EQ $Name)
        }
        function Set-VMMemory {}
        function Set-VM {}
        function Start-VM { throw 'Host must leave newly created VMs off for baseline snapshots' }
        function Checkpoint-VM {
            param($VM, $SnapshotName)
            Assert-True ($VM.State -eq 'Off') 'Baseline snapshot was not offline'
            Assert-True ($SnapshotName -eq 'Ausgangszustand') 'Wrong baseline checkpoint name'
            $script:InitialCheckpoints.Add($VM.Name)
        }
        Invoke-HostSetup
        Assert-True ($script:Created.Count -eq 4 -and $script:InitialCheckpoints.Count -eq 4) 'Wrong number of Windows VMs/checkpoints'
        foreach ($definition in $script:Definitions) {
            $created = @($script:Created | Where-Object Name -EQ $definition.Name)
            Assert-True ($created.Count -eq 1) "Missing or duplicate VM: $($definition.Name)"
            Assert-True ($created[0].Generation -eq 1 -and $created[0].Memory -eq $definition.Memory -and
                $created[0].Switch -eq $definition.Switch -and
                $created[0].Disk -eq (Get-LabDiskPath $definition)) 'Incorrect VM creation arguments'
        }
    }

    Test-Case 'host preflight finds a later VM conflict before applying global settings' {
        function Initialize-LabStorage { param([switch]$InspectOnly) Assert-True ([bool]$InspectOnly) 'Storage was changed during preflight' }
        function Get-VMSwitch {
            [pscustomobject]@{ Name = 'vSwitchBerlin'; SwitchType = 'Private' }
            [pscustomobject]@{ Name = 'vSwitchMuenchen'; SwitchType = 'Private' }
        }
        function Get-VM {
            $script:Definitions | ForEach-Object {
                $vm = New-TestVM $_
                if ($vm.Name -eq 'WKS-M') { $vm.Generation = 2 }
                $vm
            }
        }
        function Get-VMNetworkAdapter {
            param($VM)
            [pscustomobject]@{ SwitchName = ($script:Definitions | Where-Object Name -EQ $VM.Name).Switch }
        }
        function Get-VMHardDiskDrive {
            param($VM)
            [pscustomobject]@{ Path = Get-LabDiskPath ($script:Definitions | Where-Object Name -EQ $VM.Name) }
        }
        function Get-VHD { param($Path) [pscustomobject]@{ Path = $Path; ParentPath = '' } }
        function Set-VMHost { throw 'Host defaults changed before all VMs were validated' }
        function New-VMSwitch { throw 'Switch was created before all VMs were validated' }
        Assert-Throws { Invoke-HostSetup } '*WKS-M*unexpected generation/RAM/NIC/disk*'
    }

    Write-Host "`n$script:Passed tests passed."
}
finally { Remove-TestSandbox }

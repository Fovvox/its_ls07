#Requires -Version 5.1
param([string]$ScriptPath = (Join-Path $PSScriptRoot '../Configure-LS07.ps1'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. $ScriptPath -Target Cisco
. (Join-Path $PSScriptRoot 'Support.ps1')
Add-Type -Path (Join-Path $PSScriptRoot 'fixtures/CiscoIOS.cs')

$script:Passed = 0
New-TestSandbox
try {
    Test-Case 'Host creates only CSR1 with two private NICs and the named pipe' {
        $script:Created = $null
        $script:Nics = @()
        $script:SetPipe = ''
        function Get-Volume { [pscustomobject]@{ FileSystem = 'NTFS' } }
        function Get-VM { if ($script:Created) { $script:Created } }
        function Get-VMSwitch {
            [pscustomobject]@{ Name = 'vSwitchBerlin'; SwitchType = 'Private' }
            [pscustomobject]@{ Name = 'vSwitchMuenchen'; SwitchType = 'Private' }
        }
        function Test-Path { $true }
        function Get-VHD { param($Path) [pscustomobject]@{ Path = $Path; ParentPath = '' } }
        function Copy-LS07TemplateDisk {
            param($ArchiveName, $Destination)
            Assert-True ($ArchiveName -eq 'csr1.zip' -and $Destination -eq $script:CiscoDisk) 'Wrong router template'
        }
        function New-VM {
            param($Name, $Generation, $Path, $MemoryStartupBytes, $VHDPath, $SwitchName)
            Assert-True ($Name -eq 'CSR1' -and $Generation -eq 1 -and $MemoryStartupBytes -eq 2500MB -and
                $VHDPath -eq $script:CiscoDisk -and $SwitchName -eq 'vSwitchBerlin') 'Wrong router VM hardware'
            $script:Created = [pscustomobject]@{
                Name = 'CSR1'; Generation = 1; State = 'Off'; AutomaticCheckpointsEnabled = $true
                SnapshotFileLocation = ''; DynamicMemoryEnabled = $false
            }
            $script:Nics = @([pscustomobject]@{ Name = 'Network Adapter'; SwitchName = $SwitchName })
            $script:Created
        }
        function Get-VMNetworkAdapter { $script:Nics }
        function Rename-VMNetworkAdapter { param($VMName, $Name, $NewName) $script:Nics[0].Name = $NewName }
        function Add-VMNetworkAdapter {
            param($VMName, $Name, $SwitchName)
            $script:Nics += [pscustomobject]@{ Name = $Name; SwitchName = $SwitchName }
        }
        function Set-VMMemory { param($VM, $DynamicMemoryEnabled) Assert-True (-not $DynamicMemoryEnabled) 'Dynamic RAM must remain disabled' }
        function Get-VMComPort { [pscustomobject]@{ Path = $script:SetPipe } }
        function Set-VMComPort { param($VM, $Number, $Path) Assert-True ($Number -eq 1) 'Wrong COM port'; $script:SetPipe = $Path }
        function Set-VM {}
        function Start-VM { $script:Created.State = 'Running' }
        function Stop-VM { throw 'Host must not force a router shutdown' }
        Invoke-CiscoHostSetup
        Assert-True ($script:Nics.Count -eq 2 -and $script:Nics[1].SwitchName -eq 'vSwitchMuenchen') 'Wrong second NIC'
        Assert-True ($script:SetPipe -eq '\\.\pipe\serial_csr1' -and $script:Created.State -eq 'Running') 'Pipe/start missing'
    }

    Test-Case 'a named pipe assigned to another VM is never reused' {
        function Get-Volume { [pscustomobject]@{ FileSystem = 'NTFS' } }
        function Get-VM { [pscustomobject]@{ Name = 'OtherVM'; Generation = 1 } }
        function Get-VMComPort { [pscustomobject]@{ Path = $script:PipePath } }
        function New-VMSwitch { throw 'Must stop before creating switches' }
        function New-VM { throw 'Must not create a VM on an occupied pipe' }
        Assert-Throws { Invoke-CiscoHostSetup } '*already assigned*OtherVM*'
    }

    Test-Case 'VHD templates extract safely without requiring VHDX or trusting archive paths' {
        $source = 'LS07Source:\Hyper-V Development\csr1.zip'
        $physicalSource = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($source)
        $zip = [IO.Compression.ZipFile]::Open($physicalSource, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in @('../../CSR1.vhd', '../../escape.txt')) {
                $writer = [IO.StreamWriter]::new($zip.CreateEntry($name).Open())
                try { $writer.Write('Cisco fixture disk') } finally { $writer.Dispose() }
            }
        }
        finally { $zip.Dispose() }
        function Join-Path { param($Path, $ChildPath) Join-TestPath $Path $ChildPath }
        function Get-PSDrive { Microsoft.PowerShell.Management\Get-PSDrive | Where-Object Name -NE 'LS07Source' }
        function New-PSDrive {}
        function Remove-PSDrive {}
        function Get-Volume { [pscustomobject]@{ SizeRemaining = 1TB } }
        function Get-VHD { param($Path) [pscustomobject]@{ Path = $Path } }
        $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath('D:\VMs\CSR1\CSR1.vhd')
        $credential = [PSCredential]::new('fixture', (ConvertTo-SecureString 'fixture-only' -AsPlainText -Force))
        Copy-LS07TemplateDisk -ArchiveName 'csr1.zip' -Destination $destination -Credential $credential
        Assert-True ([IO.File]::ReadAllText($destination) -eq 'Cisco fixture disk') 'VHD extraction failed'
        Assert-True (@(Get-ChildItem -LiteralPath $script:Sandbox -Recurse -Filter escape.txt).Count -eq 0) 'Archive path escaped'
    }

    Test-Case 'Host refuses a different existing COM pipe instead of overwriting it' {
        function Get-Volume { [pscustomobject]@{ FileSystem = 'NTFS' } }
        function Get-LS07VMByName { $vm = Get-TestCiscoVM; $vm.State = 'Off'; $vm }
        function Assert-CiscoVM {}
        function Get-VMComPort { [pscustomobject]@{ Path = '\\.\pipe\OtherExistingPipe' } }
        function Set-VMComPort { throw 'Existing COM pipe was overwritten' }
        Assert-Throws { Invoke-CiscoHostSetup } '*Existing COM1 uses*'
    }

    Write-Host "`n$script:Passed tests passed."
}
finally { Remove-TestSandbox }
